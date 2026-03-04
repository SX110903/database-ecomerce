-- ╔══════════════════════════════════════════════════════════════════╗
-- ║   E-COMMERCE · ARQUITECTURA BACKEND COMPLETA v4.0                ║
-- ║                                                                  ║
-- ║  Patrones implementados:                                         ║
-- ║  · Materialized View Pattern                                     ║
-- ║  · Temporal Table Pattern  (valid_from / valid_to)               ║
-- ║  · Optimistic Locking      (version INT)                         ║
-- ║  · Soft Delete             (deleted_at)                          ║
-- ║  · OLTP + Closure Table para jerarquías                          ║
-- ║  · Rate Limiting en base de datos                                ║
-- ║  · Security Process: mínimo privilegio absoluto                  ║
-- ║  · DevOps: backup, rollback, punto de restauración               ║
-- ║  · Protección Junior: triggers de bloqueo + procedimientos       ║
-- ║  · LOPD / RGPD: hashing + cifrado + consentimiento               ║
-- ║  · UTF8MB4 (emojis) + InnoDB + Covering Indexes                  ║
-- ╚══════════════════════════════════════════════════════════════════╝

-- ══════════════════════════════════════════════════════════════
-- [0] CONFIGURACIÓN GLOBAL
-- ══════════════════════════════════════════════════════════════

SET NAMES utf8mb4;
SET character_set_client   = utf8mb4;
SET character_set_results  = utf8mb4;
SET collation_connection   = utf8mb4_unicode_ci;
SET GLOBAL event_scheduler = ON;

-- Activar InnoDB strict mode (rechaza datos truncados silenciosos)
SET GLOBAL innodb_strict_mode = ON;
SET GLOBAL sql_mode = 'STRICT_TRANS_TABLES,NO_ZERO_IN_DATE,NO_ZERO_DATE,
                        ERROR_FOR_DIVISION_BY_ZERO,NO_ENGINE_SUBSTITUTION';

CREATE DATABASE IF NOT EXISTS ecommerce
  CHARACTER SET  utf8mb4
  COLLATE        utf8mb4_unicode_ci;

USE ecommerce;

-- ══════════════════════════════════════════════════════════════
-- [1] USUARIOS DE BASE DE DATOS — MÍNIMO PRIVILEGIO ABSOLUTO
--
--  ec_reader   → solo SELECT  (BI, reporting)
--  ec_app      → SELECT + INSERT + UPDATE limitado, EXECUTE procedures
--  ec_pago     → EXECUTE solo procedures de pago
--  ec_admin    → SELECT + INSERT + UPDATE + EXECUTE (sin DROP/DELETE directo)
--  ec_devops   → solo EXECUTE procedures de backup/snapshot
--  ec_junior   → solo SELECT con vistas filtradas (sin PII, sin pagos) basicamente para que no la cague

-- Muchas empresas mediocres o que tienen a gente retrasada luego le hechan la culpa al junior 
-- Asi evitamos que los juniors la caguen
-- ══════════════════════════════════════════════════════════════

CREATE USER IF NOT EXISTS 'ec_reader'@'%'
  IDENTIFIED WITH caching_sha2_password BY '${EC_READER_PASS}';

CREATE USER IF NOT EXISTS 'ec_app'@'%'
  IDENTIFIED WITH caching_sha2_password BY '${EC_APP_PASS}';

CREATE USER IF NOT EXISTS 'ec_pago'@'%'
  IDENTIFIED WITH caching_sha2_password BY '${EC_PAGO_PASS}';

CREATE USER IF NOT EXISTS 'ec_admin'@'localhost'
  IDENTIFIED WITH caching_sha2_password BY '${EC_ADMIN_PASS}';

CREATE USER IF NOT EXISTS 'ec_devops'@'localhost'
  IDENTIFIED WITH caching_sha2_password BY '${EC_DEVOPS_PASS}';

CREATE USER IF NOT EXISTS 'ec_junior'@'%'
  IDENTIFIED WITH caching_sha2_password BY '${EC_JUNIOR_PASS}';

-- Rate limit a nivel de usuario MySQL
--   MAX_QUERIES_PER_HOUR   → límite de consultas por hora
--   MAX_UPDATES_PER_HOUR   → límite de escrituras
--   MAX_CONNECTIONS_PER_HOUR
--   MAX_USER_CONNECTIONS   → conexiones simultáneas
ALTER USER 'ec_app'@'%'
  WITH MAX_QUERIES_PER_HOUR    10000
       MAX_UPDATES_PER_HOUR    2000
       MAX_CONNECTIONS_PER_HOUR 500
       MAX_USER_CONNECTIONS     50;

ALTER USER 'ec_junior'@'%'
  WITH MAX_QUERIES_PER_HOUR    200
       MAX_UPDATES_PER_HOUR    0
       MAX_CONNECTIONS_PER_HOUR 10
       MAX_USER_CONNECTIONS     2;

ALTER USER 'ec_reader'@'%'
  WITH MAX_QUERIES_PER_HOUR    5000
       MAX_CONNECTIONS_PER_HOUR 100
       MAX_USER_CONNECTIONS     20;

FLUSH PRIVILEGES;

-- ══════════════════════════════════════════════════════════════
-- [2] AUDITORÍA GLOBAL (append-only — NUNCA se borra)
-- ══════════════════════════════════════════════════════════════

CREATE TABLE auditoria (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  tabla           VARCHAR(64)     NOT NULL,
  fila_id         BIGINT UNSIGNED NOT NULL,
  accion          ENUM('INSERT','UPDATE','DELETE','TRUNCATE','DROP',
                       'GRANT','REVOKE','LOGIN','PROCEDURE_CALL') NOT NULL,
  campo           VARCHAR(64),
  valor_anterior  TEXT            CHARACTER SET utf8mb4,
  valor_nuevo     TEXT            CHARACTER SET utf8mb4,
  usuario_db      VARCHAR(80)     NOT NULL DEFAULT (CURRENT_USER()),
  usuario_app_id  BIGINT UNSIGNED,
  ip              VARCHAR(45),
  user_agent      VARCHAR(255),
  duracion_ms     INT UNSIGNED,
  sesion_id       VARCHAR(64),
  fecha           DATETIME(6)     NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_tabla_fila  (tabla, fila_id),
  INDEX idx_fecha       (fecha),
  INDEX idx_usuario_db  (usuario_db),
  INDEX idx_accion      (accion, fecha)
) ENGINE=InnoDB
  CHARACTER SET utf8mb4
  COLLATE utf8mb4_unicode_ci
  COMMENT='Append-only. Ningún usuario tiene DELETE/UPDATE sobre esta tabla.';

-- ══════════════════════════════════════════════════════════════
-- [3] RATE LIMITING DE APLICACIÓN
--  Control de frecuencia de consultas por cliente/IP/endpoint
--  independiente del rate limit de MySQL.
-- ══════════════════════════════════════════════════════════════

CREATE TABLE rate_limit_reglas (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  nombre          VARCHAR(80)     NOT NULL UNIQUE,
  endpoint        VARCHAR(150),
  max_peticiones  INT UNSIGNED    NOT NULL,
  ventana_segundos INT UNSIGNED   NOT NULL,
  bloqueo_segundos INT UNSIGNED   NOT NULL DEFAULT 60,
  activa          TINYINT(1)      NOT NULL DEFAULT 1
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

CREATE TABLE rate_limit_log (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  regla_id        BIGINT UNSIGNED NOT NULL,
  clave           VARCHAR(150)    NOT NULL,   -- IP o cliente_hash
  peticiones      INT UNSIGNED    NOT NULL DEFAULT 1,
  ventana_inicio  DATETIME(6)     NOT NULL,
  bloqueado_hasta DATETIME(6)     DEFAULT NULL,
  INDEX idx_clave_regla  (regla_id, clave, ventana_inicio),
  INDEX idx_bloqueado    (bloqueado_hasta),
  CONSTRAINT fk_rl_regla FOREIGN KEY (regla_id)
    REFERENCES rate_limit_reglas(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

INSERT INTO rate_limit_reglas
  (nombre, endpoint, max_peticiones, ventana_segundos, bloqueo_segundos)
VALUES
  ('catalogo_listado',   '/api/productos',       100, 60,   30),
  ('detalle_producto',   '/api/productos/:id',   200, 60,   30),
  ('crear_pedido',       '/api/pedidos',           5, 60,  300),
  ('checkout_pago',      '/api/pagos',             3, 60,  600),
  ('login',              '/api/auth/login',       10, 60, 1800),
  ('busqueda',           '/api/busqueda',         60, 60,   60),
  ('aplicar_cupon',      '/api/cupones/validar',  10, 60,  120),
  ('solicitar_reembolso','/api/reembolsos',        3, 300, 600);

-- ══════════════════════════════════════════════════════════════
-- [4] DEVOPS: SNAPSHOTS Y PUNTOS DE RESTAURACIÓN
--  Registro de backups, deploys y rollbacks desde la propia DB.
--  Esto me ayudara a futuro con JENKINS y Promethus para hacer Monitoring y hacer multideployement en multiples servicios 
-- ══════════════════════════════════════════════════════════════

CREATE TABLE devops_snapshots (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  tipo            ENUM('backup_full','backup_incremental',
                       'snapshot_pre_deploy','snapshot_post_deploy',
                       'rollback','migracion') NOT NULL,
  version_app     VARCHAR(30),
  descripcion     VARCHAR(500),
  ruta_fichero    VARCHAR(500),
  checksum_sha256 CHAR(64),
  tamano_bytes    BIGINT UNSIGNED,
  estado          ENUM('en_progreso','completado','fallido','restaurado')
                  NOT NULL DEFAULT 'en_progreso',
  ejecutado_por   VARCHAR(80)     NOT NULL DEFAULT (CURRENT_USER()),
  inicio          DATETIME(6)     NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  fin             DATETIME(6),
  notas           TEXT
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

CREATE TABLE devops_migraciones (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  version         VARCHAR(30)     NOT NULL UNIQUE,  -- '004_add_descuentos'
  nombre          VARCHAR(200)    NOT NULL,
  checksum        CHAR(64)        NOT NULL,
  estado          ENUM('pendiente','aplicada','revertida','fallida')
                  NOT NULL DEFAULT 'pendiente',
  aplicada_en     DATETIME(6),
  revertida_en    DATETIME(6),
  ejecutada_por   VARCHAR(80),
  sql_up          LONGTEXT,   -- DDL de aplicar
  sql_down        LONGTEXT,   -- DDL de revertir (rollback)
  duracion_ms     INT UNSIGNED,
  INDEX idx_version (version),
  INDEX idx_estado  (estado)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- ══════════════════════════════════════════════════════════════
-- [5] ORIGEN / FABRICANTES / PAÍSES
-- ══════════════════════════════════════════════════════════════

CREATE TABLE paises (
  codigo   CHAR(2)      NOT NULL PRIMARY KEY,
  nombre   VARCHAR(100) NOT NULL,
  region   VARCHAR(80),
  activo   TINYINT(1)   NOT NULL DEFAULT 1
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

INSERT INTO paises (codigo, nombre, region) VALUES
  ('ES','España','Europa'),('CN','China','Asia'),
  ('DE','Alemania','Europa'),('US','Estados Unidos','América'),
  ('PT','Portugal','Europa'),('IT','Italia','Europa'),
  ('IN','India','Asia'),('FR','Francia','Europa'),
  ('MA','Marruecos','África'),('TR','Turquía','Asia'),
  ('GB','Reino Unido','Europa'),('JP','Japón','Asia');

CREATE TABLE fabricantes (
  id               BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  nombre           VARCHAR(255)  NOT NULL,
  nombre_comercial VARCHAR(255),
  pais_codigo      CHAR(2)       NOT NULL,
  ciudad           VARCHAR(100),
  certificaciones  JSON,
  activo           TINYINT(1)    NOT NULL DEFAULT 1,
  deleted_at       DATETIME      DEFAULT NULL,
  valid_from       DATETIME(6)   NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  valid_to         DATETIME(6)   NOT NULL DEFAULT '9999-12-31 23:59:59',
  version          INT UNSIGNED  NOT NULL DEFAULT 0,
  creado_en        DATETIME(6)   NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_pais    (pais_codigo),
  INDEX idx_activo  (activo, deleted_at),
  CONSTRAINT fk_fab_pais FOREIGN KEY (pais_codigo) REFERENCES paises(codigo)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- ══════════════════════════════════════════════════════════════
-- [6] CATEGORÍAS JERÁRQUICAS (Closure Table)
-- ══════════════════════════════════════════════════════════════

CREATE TABLE categorias (
  id          BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  slug        VARCHAR(120)  NOT NULL UNIQUE,
  nombre      VARCHAR(120)  NOT NULL,
  descripcion VARCHAR(500),
  imagen_url  VARCHAR(500),
  activa      TINYINT(1)    NOT NULL DEFAULT 1,
  posicion    SMALLINT UNSIGNED DEFAULT 0,
  deleted_at  DATETIME      DEFAULT NULL,
  version     INT UNSIGNED  NOT NULL DEFAULT 0,
  creado_en   DATETIME(6)   NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_slug   (slug),
  INDEX idx_activa (activa, deleted_at)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

CREATE TABLE categorias_closure (
  ancestro_id      BIGINT UNSIGNED NOT NULL,
  descendiente_id  BIGINT UNSIGNED NOT NULL,
  profundidad      TINYINT UNSIGNED NOT NULL DEFAULT 0,
  PRIMARY KEY (ancestro_id, descendiente_id),
  CONSTRAINT fk_cl_anc  FOREIGN KEY (ancestro_id)    REFERENCES categorias(id),
  CONSTRAINT fk_cl_desc FOREIGN KEY (descendiente_id) REFERENCES categorias(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- ══════════════════════════════════════════════════════════════
-- [7] PRODUCTOS — TABLA BASE CON TODOS LOS PATRONES
-- ══════════════════════════════════════════════════════════════

CREATE TABLE productos (
  id                   BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  sku                  VARCHAR(64)    NOT NULL UNIQUE,
  ean                  VARCHAR(13)    DEFAULT NULL,
  nombre               VARCHAR(255)   NOT NULL,
  -- Descripciones
  descripcion_corta    VARCHAR(500)   CHARACTER SET utf8mb4,
  descripcion_larga    LONGTEXT       CHARACTER SET utf8mb4,
  descripcion_seo      TEXT           CHARACTER SET utf8mb4,
  titulo_seo           VARCHAR(70),
  meta_keywords        VARCHAR(255),
  -- Precios
  precio               DECIMAL(12,2)  NOT NULL,
  precio_coste         DECIMAL(12,2)  DEFAULT NULL,
  precio_comparacion   DECIMAL(12,2)  DEFAULT NULL,
  -- Clasificación
  categoria            ENUM('ropa','alimento_deportivo','otro') NOT NULL,
  categoria_id         BIGINT UNSIGNED DEFAULT NULL,
  fabricante_id        BIGINT UNSIGNED DEFAULT NULL,
  pais_fabricacion     CHAR(2)         DEFAULT NULL,
  pais_origen          CHAR(2)         DEFAULT NULL,
  -- Métricas
  peso_kg              DECIMAL(8,3)    DEFAULT NULL,
  puntuacion_media     DECIMAL(3,2)    DEFAULT NULL,
  total_resenas        INT UNSIGNED    NOT NULL DEFAULT 0,
  destacado            TINYINT(1)      NOT NULL DEFAULT 0,
  nuevo                TINYINT(1)      NOT NULL DEFAULT 0,
  -- Soft Delete
  deleted_at           DATETIME        DEFAULT NULL,
  -- Temporal Table Pattern
  valid_from           DATETIME(6)     NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  valid_to             DATETIME(6)     NOT NULL DEFAULT '9999-12-31 23:59:59',
  -- Optimistic Locking
  version              INT UNSIGNED    NOT NULL DEFAULT 0,
  -- Timestamps
  creado_en            DATETIME(6)     NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  actualizado_en       DATETIME(6)     NOT NULL DEFAULT CURRENT_TIMESTAMP(6)
                                       ON UPDATE CURRENT_TIMESTAMP(6),
  -- Índices funcionales y covering
  INDEX idx_categoria     (categoria, deleted_at),
  INDEX idx_categoria_id  (categoria_id, deleted_at),
  INDEX idx_fabricante    (fabricante_id),
  INDEX idx_pais          (pais_fabricacion),
  INDEX idx_ean           (ean),
  INDEX idx_destacado     (destacado, deleted_at),
  INDEX idx_nuevo         (nuevo, deleted_at),
  INDEX idx_valid         (valid_from, valid_to),
  -- Covering index para el listado de catálogo (la query más frecuente)
  INDEX idx_catalogo_covering (categoria_id, deleted_at, precio, id, nombre, sku),
  CONSTRAINT fk_prod_categoria  FOREIGN KEY (categoria_id)   REFERENCES categorias(id),
  CONSTRAINT fk_prod_fabricante FOREIGN KEY (fabricante_id)  REFERENCES fabricantes(id),
  CONSTRAINT fk_prod_pais_fab   FOREIGN KEY (pais_fabricacion) REFERENCES paises(codigo),
  CONSTRAINT fk_prod_pais_orig  FOREIGN KEY (pais_origen)    REFERENCES paises(codigo)
) ENGINE=InnoDB
  CHARACTER SET utf8mb4
  COLLATE utf8mb4_unicode_ci;

-- Historial temporal de productos
CREATE TABLE productos_historial (
  id           BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  producto_id  BIGINT UNSIGNED NOT NULL,
  sku          VARCHAR(64),
  nombre       VARCHAR(255),
  precio       DECIMAL(12,2),
  valid_from   DATETIME(6),
  valid_to     DATETIME(6),
  version      INT UNSIGNED,
  archivado_en DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_producto (producto_id),
  INDEX idx_fecha    (archivado_en)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- ── SUBTABLA: ROPA ───────────────────────────────────────────
CREATE TABLE ropa (
  id           BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  producto_id  BIGINT UNSIGNED NOT NULL UNIQUE,
  talla        VARCHAR(10),
  color        VARCHAR(50)    CHARACTER SET utf8mb4,
  genero       ENUM('hombre','mujer','unisex','nino') DEFAULT 'unisex',
  material     VARCHAR(100),
  composicion  VARCHAR(255),   -- '80% algodón, 20% poliéster'
  instrucciones_lavado VARCHAR(255),
  valid_from   DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  valid_to     DATETIME(6)    NOT NULL DEFAULT '9999-12-31 23:59:59',
  version      INT UNSIGNED   NOT NULL DEFAULT 0,
  deleted_at   DATETIME       DEFAULT NULL,
  CONSTRAINT fk_ropa_producto
    FOREIGN KEY (producto_id) REFERENCES productos(id) ON DELETE CASCADE
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- ── SUBTABLA: ALIMENTOS DEPORTIVOS ──────────────────────────
CREATE TABLE alimentos_deportivos (
  id                BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  producto_id       BIGINT UNSIGNED NOT NULL UNIQUE,
  sabor             VARCHAR(50)   CHARACTER SET utf8mb4,
  peso_gramos       DECIMAL(8,2),
  calorias_100g     DECIMAL(6,2),
  proteinas_g       DECIMAL(6,2),
  carbohidratos_g   DECIMAL(6,2),
  grasas_g          DECIMAL(6,2),
  fibra_g           DECIMAL(6,2),
  azucares_g        DECIMAL(6,2),
  sal_g             DECIMAL(6,2),
  ingredientes      TEXT          CHARACTER SET utf8mb4,
  alergenos         JSON,          -- ['gluten','lactosa','soja']
  apto_vegano       TINYINT(1)    DEFAULT 0,
  apto_vegetariano  TINYINT(1)    DEFAULT 0,
  apto_celiaco      TINYINT(1)    DEFAULT 0,
  fecha_caducidad   DATE,
  lote              VARCHAR(50),
  valid_from        DATETIME(6)   NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  valid_to          DATETIME(6)   NOT NULL DEFAULT '9999-12-31 23:59:59',
  version           INT UNSIGNED  NOT NULL DEFAULT 0,
  deleted_at        DATETIME      DEFAULT NULL,
  CONSTRAINT fk_alim_producto
    FOREIGN KEY (producto_id) REFERENCES productos(id) ON DELETE CASCADE
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- ══════════════════════════════════════════════════════════════
-- [8] IMÁGENES DE PRODUCTO (CDN multi-resolución)
-- ══════════════════════════════════════════════════════════════

CREATE TABLE producto_imagenes (
  id           BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  producto_id  BIGINT UNSIGNED NOT NULL,
  posicion     TINYINT UNSIGNED NOT NULL DEFAULT 0,
  es_principal TINYINT(1)       NOT NULL DEFAULT 0,
  url_original VARCHAR(500)     NOT NULL,
  url_thumb    VARCHAR(500),
  url_medium   VARCHAR(500),
  url_large    VARCHAR(500),
  url_webp     VARCHAR(500),
  url_avif     VARCHAR(500),
  alt_text     VARCHAR(255)     CHARACTER SET utf8mb4,
  titulo       VARCHAR(255)     CHARACTER SET utf8mb4,
  ancho_px     SMALLINT UNSIGNED,
  alto_px      SMALLINT UNSIGNED,
  tamano_bytes INT UNSIGNED,
  formato      ENUM('jpg','png','webp','avif','gif') DEFAULT 'jpg',
  cdn_provider VARCHAR(50),    -- 'cloudflare','cloudinary','s3'
  deleted_at   DATETIME        DEFAULT NULL,
  creado_en    DATETIME(6)     NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_producto_pos  (producto_id, posicion),
  INDEX idx_principal     (producto_id, es_principal),
  CONSTRAINT fk_img_producto
    FOREIGN KEY (producto_id) REFERENCES productos(id) ON DELETE CASCADE
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- ══════════════════════════════════════════════════════════════
-- [9] TAGS / ETIQUETAS
-- ══════════════════════════════════════════════════════════════

CREATE TABLE tags (
  id        BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  slug      VARCHAR(80) NOT NULL UNIQUE,
  nombre    VARCHAR(80) NOT NULL CHARACTER SET utf8mb4,
  color_hex CHAR(7)     DEFAULT '#6b7280'
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

CREATE TABLE producto_tags (
  producto_id BIGINT UNSIGNED NOT NULL,
  tag_id      BIGINT UNSIGNED NOT NULL,
  PRIMARY KEY (producto_id, tag_id),
  CONSTRAINT fk_pt_producto FOREIGN KEY (producto_id) REFERENCES productos(id) ON DELETE CASCADE,
  CONSTRAINT fk_pt_tag      FOREIGN KEY (tag_id)      REFERENCES tags(id)      ON DELETE CASCADE
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- ══════════════════════════════════════════════════════════════
-- [10] STOCK Y PROVEEDORES
-- ══════════════════════════════════════════════════════════════

CREATE TABLE proveedores (
  id         BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  nombre     VARCHAR(255) NOT NULL,
  email      VARCHAR(255),
  telefono   VARCHAR(30),
  pais       CHAR(2),
  activo     TINYINT(1)   NOT NULL DEFAULT 1,
  deleted_at DATETIME     DEFAULT NULL,
  valid_from DATETIME(6)  NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  valid_to   DATETIME(6)  NOT NULL DEFAULT '9999-12-31 23:59:59',
  version    INT UNSIGNED NOT NULL DEFAULT 0,
  creado_en  DATETIME(6)  NOT NULL DEFAULT CURRENT_TIMESTAMP(6)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

CREATE TABLE stock (
  id           BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  producto_id  BIGINT UNSIGNED NOT NULL,
  proveedor_id BIGINT UNSIGNED NOT NULL,
  cantidad     INT UNSIGNED    NOT NULL DEFAULT 0,
  cantidad_reservada INT UNSIGNED NOT NULL DEFAULT 0,
  ubicacion    VARCHAR(100),
  version      INT UNSIGNED    NOT NULL DEFAULT 0,
  actualizado_en DATETIME(6)   NOT NULL DEFAULT CURRENT_TIMESTAMP(6)
                               ON UPDATE CURRENT_TIMESTAMP(6),
  UNIQUE KEY uq_producto_proveedor (producto_id, proveedor_id),
  -- Columna generada: stock disponible real
  disponible   INT GENERATED ALWAYS AS
                 (GREATEST(0, CAST(cantidad AS SIGNED) - CAST(cantidad_reservada AS SIGNED)))
               VIRTUAL,
  CONSTRAINT fk_stock_producto  FOREIGN KEY (producto_id)  REFERENCES productos(id),
  CONSTRAINT fk_stock_proveedor FOREIGN KEY (proveedor_id) REFERENCES proveedores(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
-- ══════════════════════════════════════════════════════════════
-- [11] CLIENTES — SEPARACIÓN MÁXIMA LOPD/RGPD
--  clientes         → identificador público (hash email)
--  clientes_privado → PII cifrada (AES / vault externo)
--  direcciones      → datos postales (calle cifrada)
-- ══════════════════════════════════════════════════════════════

CREATE TABLE clientes (
  id           BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  email_hash   CHAR(64)       NOT NULL UNIQUE,  -- SHA-256 hex
  username     VARCHAR(80),
  estado       ENUM('activo','suspendido','baja_solicitada','dado_de_baja')
               NOT NULL DEFAULT 'activo',
  deleted_at   DATETIME       DEFAULT NULL,
  valid_from   DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  valid_to     DATETIME(6)    NOT NULL DEFAULT '9999-12-31 23:59:59',
  version      INT UNSIGNED   NOT NULL DEFAULT 0,
  creado_en    DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_email_hash (email_hash),
  INDEX idx_estado     (estado, deleted_at)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

CREATE TABLE clientes_privado (
  id                     BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  cliente_id             BIGINT UNSIGNED NOT NULL UNIQUE,
  nombre_cifrado         VARBINARY(512),
  apellido_cifrado       VARBINARY(512),
  telefono_cifrado       VARBINARY(256),
  dni_hash               CHAR(64),
  fecha_nac              DATE,
  -- LOPD
  consentimiento_rgpd    TINYINT(1)    NOT NULL DEFAULT 0,
  fecha_consentimiento   DATETIME,
  consentimiento_marketing TINYINT(1)  NOT NULL DEFAULT 0,
  fecha_baja_solicitada  DATETIME      DEFAULT NULL,
  -- Derecho al olvido: fecha en que se anonimizaron los datos
  anonimizado_en         DATETIME      DEFAULT NULL,
  version                INT UNSIGNED  NOT NULL DEFAULT 0,
  CONSTRAINT fk_priv_cliente
    FOREIGN KEY (cliente_id) REFERENCES clientes(id) ON DELETE CASCADE
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

CREATE TABLE direcciones (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  cliente_id      BIGINT UNSIGNED NOT NULL,
  alias           VARCHAR(50)    DEFAULT 'Casa',
  linea1_cifrado  VARBINARY(512),
  linea2          VARCHAR(100),
  ciudad          VARCHAR(100),
  provincia       VARCHAR(100),
  codigo_postal   VARCHAR(10),
  pais            CHAR(2)        NOT NULL DEFAULT 'ES',
  es_principal    TINYINT(1)     NOT NULL DEFAULT 0,
  deleted_at      DATETIME       DEFAULT NULL,
  version         INT UNSIGNED   NOT NULL DEFAULT 0,
  CONSTRAINT fk_dir_cliente
    FOREIGN KEY (cliente_id) REFERENCES clientes(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

CREATE TABLE resenas (
  id          BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  producto_id BIGINT UNSIGNED NOT NULL,
  cliente_id  BIGINT UNSIGNED NOT NULL,
  pedido_id   BIGINT UNSIGNED DEFAULT NULL,
  puntuacion  TINYINT UNSIGNED NOT NULL,
  titulo      VARCHAR(150)   CHARACTER SET utf8mb4,
  cuerpo      TEXT           CHARACTER SET utf8mb4,
  verificada  TINYINT(1)     NOT NULL DEFAULT 0,
  estado      ENUM('pendiente','publicada','rechazada') NOT NULL DEFAULT 'pendiente',
  deleted_at  DATETIME       DEFAULT NULL,
  creado_en   DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_producto_estado (producto_id, estado, deleted_at),
  CONSTRAINT fk_res_producto FOREIGN KEY (producto_id) REFERENCES productos(id),
  CONSTRAINT fk_res_cliente  FOREIGN KEY (cliente_id)  REFERENCES clientes(id),
  CONSTRAINT chk_puntuacion  CHECK (puntuacion BETWEEN 1 AND 5)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- ══════════════════════════════════════════════════════════════
-- [12] DESCUENTOS, REBAJAS Y CUPONES
-- ══════════════════════════════════════════════════════════════

CREATE TABLE campanas_descuento (
  id          BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  nombre      VARCHAR(150)   NOT NULL,
  tipo        ENUM('rebaja_temporada','black_friday','flash_sale',
                   'liquidacion','bienvenida','fidelizacion','manual') NOT NULL DEFAULT 'manual',
  inicio      DATETIME       NOT NULL,
  fin         DATETIME       NOT NULL,
  activa      TINYINT(1)     NOT NULL DEFAULT 1,
  prioridad   TINYINT UNSIGNED NOT NULL DEFAULT 0,
  acumulable  TINYINT(1)     NOT NULL DEFAULT 0,
  deleted_at  DATETIME       DEFAULT NULL,
  version     INT UNSIGNED   NOT NULL DEFAULT 0,
  creado_en   DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_activa_fechas (activa, inicio, fin),
  CONSTRAINT chk_camp_fechas CHECK (fin > inicio)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

CREATE TABLE reglas_descuento (
  id               BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  campana_id       BIGINT UNSIGNED NOT NULL,
  nombre           VARCHAR(150)   NOT NULL,
  tipo_descuento   ENUM('porcentaje','importe_fijo','precio_especial',
                        '2x1','3x2','envio_gratis','regalo') NOT NULL DEFAULT 'porcentaje',
  valor            DECIMAL(10,2)  NOT NULL DEFAULT 0,
  precio_especial  DECIMAL(12,2)  DEFAULT NULL,
  minimo_importe   DECIMAL(12,2)  DEFAULT NULL,
  minimo_cantidad  INT UNSIGNED   DEFAULT NULL,
  maximo_descuento DECIMAL(12,2)  DEFAULT NULL,
  aplica_a         ENUM('producto','categoria','carrito','envio') NOT NULL DEFAULT 'producto',
  activa           TINYINT(1)     NOT NULL DEFAULT 1,
  version          INT UNSIGNED   NOT NULL DEFAULT 0,
  CONSTRAINT fk_rd_campana FOREIGN KEY (campana_id) REFERENCES campanas_descuento(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

CREATE TABLE producto_descuentos (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  producto_id     BIGINT UNSIGNED NOT NULL,
  regla_id        BIGINT UNSIGNED NOT NULL,
  precio_rebajado DECIMAL(12,2)  NOT NULL,
  precio_original DECIMAL(12,2)  NOT NULL,
  ahorro          DECIMAL(12,2)  GENERATED ALWAYS AS
                    (precio_original - precio_rebajado) STORED,
  pct_descuento   DECIMAL(5,2)   GENERATED ALWAYS AS
                    (ROUND((precio_original - precio_rebajado) / precio_original * 100, 2)) STORED,
  version         INT UNSIGNED   NOT NULL DEFAULT 0,
  UNIQUE KEY uq_prod_regla (producto_id, regla_id),
  CONSTRAINT fk_pd_producto FOREIGN KEY (producto_id) REFERENCES productos(id),
  CONSTRAINT fk_pd_regla    FOREIGN KEY (regla_id)    REFERENCES reglas_descuento(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

CREATE TABLE categoria_descuentos (
  id           BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  categoria_id BIGINT UNSIGNED NOT NULL,
  regla_id     BIGINT UNSIGNED NOT NULL,
  version      INT UNSIGNED    NOT NULL DEFAULT 0,
  UNIQUE KEY uq_cat_regla (categoria_id, regla_id),
  CONSTRAINT fk_cd_categoria FOREIGN KEY (categoria_id) REFERENCES categorias(id),
  CONSTRAINT fk_cd_regla     FOREIGN KEY (regla_id)     REFERENCES reglas_descuento(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

CREATE TABLE cupones (
  id               BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  codigo           VARCHAR(50)    NOT NULL UNIQUE,
  regla_id         BIGINT UNSIGNED NOT NULL,
  usos_maximos     INT UNSIGNED   DEFAULT NULL,
  usos_por_cliente TINYINT UNSIGNED DEFAULT 1,
  usos_actuales    INT UNSIGNED   NOT NULL DEFAULT 0,
  cliente_id       BIGINT UNSIGNED DEFAULT NULL,
  inicio           DATETIME       NOT NULL,
  fin              DATETIME       NOT NULL,
  activo           TINYINT(1)     NOT NULL DEFAULT 1,
  deleted_at       DATETIME       DEFAULT NULL,
  version          INT UNSIGNED   NOT NULL DEFAULT 0,
  creado_en        DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_codigo        (codigo),
  INDEX idx_activo_fechas (activo, inicio, fin),
  CONSTRAINT fk_cup_regla   FOREIGN KEY (regla_id)   REFERENCES reglas_descuento(id),
  CONSTRAINT fk_cup_cliente FOREIGN KEY (cliente_id) REFERENCES clientes(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

CREATE TABLE cupones_uso (
  id                 BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  cupon_id           BIGINT UNSIGNED NOT NULL,
  pedido_id          BIGINT UNSIGNED NOT NULL,
  cliente_id         BIGINT UNSIGNED NOT NULL,
  descuento_aplicado DECIMAL(12,2)  NOT NULL,
  usado_en           DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  UNIQUE KEY uq_cupon_pedido (cupon_id, pedido_id),
  CONSTRAINT fk_cu_cupon   FOREIGN KEY (cupon_id)   REFERENCES cupones(id),
  CONSTRAINT fk_cu_cliente FOREIGN KEY (cliente_id) REFERENCES clientes(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- ══════════════════════════════════════════════════════════════
-- [13] PEDIDOS Y DETALLE
-- ══════════════════════════════════════════════════════════════

CREATE TABLE pedidos (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  cliente_id      BIGINT UNSIGNED NOT NULL,
  direccion_id    BIGINT UNSIGNED NOT NULL,
  cupon_id        BIGINT UNSIGNED DEFAULT NULL,
  descuento_cupon DECIMAL(12,2)  NOT NULL DEFAULT 0.00,
  estado          ENUM('pendiente','confirmado','preparacion',
                       'enviado','entregado','cancelado','devuelto')
                  NOT NULL DEFAULT 'pendiente',
  total           DECIMAL(12,2)  NOT NULL DEFAULT 0.00,
  moneda          CHAR(3)        NOT NULL DEFAULT 'EUR',
  notas           TEXT           CHARACTER SET utf8mb4,
  deleted_at      DATETIME       DEFAULT NULL,
  valid_from      DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  valid_to        DATETIME(6)    NOT NULL DEFAULT '9999-12-31 23:59:59',
  version         INT UNSIGNED   NOT NULL DEFAULT 0,
  creado_en       DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  actualizado_en  DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6)
                                 ON UPDATE CURRENT_TIMESTAMP(6),
  INDEX idx_cliente (cliente_id),
  INDEX idx_estado  (estado, deleted_at),
  INDEX idx_creado  (creado_en),
  CONSTRAINT fk_pedido_cliente  FOREIGN KEY (cliente_id)   REFERENCES clientes(id),
  CONSTRAINT fk_pedido_dir      FOREIGN KEY (direccion_id) REFERENCES direcciones(id),
  CONSTRAINT fk_pedido_cupon    FOREIGN KEY (cupon_id)     REFERENCES cupones(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

CREATE TABLE detalle_pedido (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  pedido_id       BIGINT UNSIGNED NOT NULL,
  producto_id     BIGINT UNSIGNED NOT NULL,
  cantidad        SMALLINT UNSIGNED NOT NULL DEFAULT 1,
  precio_unitario DECIMAL(12,2)  NOT NULL,
  descuento       DECIMAL(5,2)   NOT NULL DEFAULT 0,
  subtotal        DECIMAL(12,2)  GENERATED ALWAYS AS
                    (cantidad * precio_unitario * (1 - descuento/100)) STORED,
  version         INT UNSIGNED   NOT NULL DEFAULT 0,
  INDEX idx_pedido   (pedido_id),
  INDEX idx_producto (producto_id),
  CONSTRAINT fk_dp_pedido   FOREIGN KEY (pedido_id)   REFERENCES pedidos(id) ON DELETE CASCADE,
  CONSTRAINT fk_dp_producto FOREIGN KEY (producto_id) REFERENCES productos(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- ══════════════════════════════════════════════════════════════
-- [14] PAGOS — INMUTABLES POR DISEÑO
-- ══════════════════════════════════════════════════════════════

CREATE TABLE tipo_pagos (
  id            BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  nombre        VARCHAR(80)  NOT NULL UNIQUE,
  descripcion   VARCHAR(255),
  activo        TINYINT(1)   NOT NULL DEFAULT 1,
  admite_cuotas TINYINT(1)   NOT NULL DEFAULT 0,
  max_cuotas    TINYINT UNSIGNED NOT NULL DEFAULT 1
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

INSERT INTO tipo_pagos (nombre, descripcion, activo, admite_cuotas, max_cuotas)
VALUES
  ('tarjeta_credito',  'Visa / Mastercard / Amex',           1, 1, 36),
  ('tarjeta_debito',   'Visa Débito / Maestro',              1, 0,  1),
  ('bizum',            'Pago inmediato móvil',               1, 0,  1),
  ('transferencia',    'Transferencia bancaria SEPA',        1, 0,  1),
  ('paypal',           'PayPal',                             1, 1, 12),
  ('aplazame',         'Aplazame — financiación al consumo', 1, 1, 36),
  ('cofidis',          'Cofidis Pay',                        1, 1, 48),
  ('contra_reembolso', 'Pago en entrega',                   1, 0,  1);

CREATE TABLE medios_pago (
  id            BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  cliente_id    BIGINT UNSIGNED NOT NULL,
  tipo_pago_id  BIGINT UNSIGNED NOT NULL,
  token_psp     VARCHAR(255)   NOT NULL,
  ultimos4      CHAR(4),
  caducidad_mes TINYINT UNSIGNED,
  caducidad_anyo SMALLINT UNSIGNED,
  es_principal  TINYINT(1)     NOT NULL DEFAULT 0,
  deleted_at    DATETIME       DEFAULT NULL,
  version       INT UNSIGNED   NOT NULL DEFAULT 0,
  creado_en     DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  CONSTRAINT fk_mp_cliente FOREIGN KEY (cliente_id)   REFERENCES clientes(id),
  CONSTRAINT fk_mp_tipo    FOREIGN KEY (tipo_pago_id) REFERENCES tipo_pagos(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- Tabla de pagos — solo crece (append-only lógico)
CREATE TABLE pagos (
  id             BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  pedido_id      BIGINT UNSIGNED NOT NULL,
  medio_pago_id  BIGINT UNSIGNED NOT NULL,
  tipo_pago_id   BIGINT UNSIGNED NOT NULL,
  importe_total  DECIMAL(12,2)  NOT NULL,
  moneda         CHAR(3)        NOT NULL DEFAULT 'EUR',
  estado         ENUM('iniciado','autorizado','capturado',
                      'rechazado','reembolsado','reembolso_parcial')
                 NOT NULL DEFAULT 'iniciado',
  referencia_psp VARCHAR(255),
  valid_from     DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  valid_to       DATETIME(6)    NOT NULL DEFAULT '9999-12-31 23:59:59',
  version        INT UNSIGNED   NOT NULL DEFAULT 0,
  creado_en      DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_pedido (pedido_id),
  INDEX idx_estado (estado),
  CONSTRAINT fk_pago_pedido FOREIGN KEY (pedido_id)     REFERENCES pedidos(id),
  CONSTRAINT fk_pago_medio  FOREIGN KEY (medio_pago_id) REFERENCES medios_pago(id),
  CONSTRAINT fk_pago_tipo   FOREIGN KEY (tipo_pago_id)  REFERENCES tipo_pagos(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- Log inmutable de estados (append-only absoluto)
CREATE TABLE pago_estados_log (
  id               BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  pago_id          BIGINT UNSIGNED NOT NULL,
  estado_anterior  ENUM('iniciado','autorizado','capturado',
                        'rechazado','reembolsado','reembolso_parcial') DEFAULT NULL,
  estado_nuevo     ENUM('iniciado','autorizado','capturado',
                        'rechazado','reembolsado','reembolso_parcial') NOT NULL,
  importe_afectado DECIMAL(12,2),
  referencia_psp   VARCHAR(255),
  motivo           VARCHAR(500),
  usuario_db       VARCHAR(80)    NOT NULL DEFAULT (CURRENT_USER()),
  ip_origen        VARCHAR(45),
  registrado_en    DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_pago  (pago_id),
  INDEX idx_fecha (registrado_en),
  CONSTRAINT fk_log_pago FOREIGN KEY (pago_id) REFERENCES pagos(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci
  COMMENT='Append-only absoluto. Triggers bloquean UPDATE y DELETE.';

-- Cuotas de pago aplazado
CREATE TABLE pago_cuotas (
  id                BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  pago_id           BIGINT UNSIGNED NOT NULL,
  numero_cuota      TINYINT UNSIGNED NOT NULL,
  importe           DECIMAL(12,2)  NOT NULL,
  fecha_vencimiento DATE           NOT NULL,
  fecha_cobro       DATETIME       DEFAULT NULL,
  estado            ENUM('pendiente','cobrada','vencida','cancelada')
                    NOT NULL DEFAULT 'pendiente',
  version           INT UNSIGNED   NOT NULL DEFAULT 0,
  UNIQUE KEY uq_pago_cuota (pago_id, numero_cuota),
  CONSTRAINT fk_cuota_pago FOREIGN KEY (pago_id) REFERENCES pagos(id) ON DELETE CASCADE
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- ══════════════════════════════════════════════════════════════
-- [15] REEMBOLSOS
-- ══════════════════════════════════════════════════════════════

CREATE TABLE reembolsos (
  id                  BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  pago_id             BIGINT UNSIGNED NOT NULL,
  pedido_id           BIGINT UNSIGNED NOT NULL,
  motivo              ENUM('devolucion_producto','error_cobro','duplicado',
                           'fraude','insatisfaccion','otro') NOT NULL,
  descripcion         VARCHAR(500)   CHARACTER SET utf8mb4,
  importe_solicitado  DECIMAL(12,2)  NOT NULL,
  importe_aprobado    DECIMAL(12,2)  DEFAULT NULL,
  estado              ENUM('solicitado','en_revision','aprobado',
                           'rechazado','procesado','fallido')
                      NOT NULL DEFAULT 'solicitado',
  referencia_psp_ref  VARCHAR(255)   DEFAULT NULL,
  solicitado_por      BIGINT UNSIGNED NOT NULL,
  aprobado_por        BIGINT UNSIGNED DEFAULT NULL,
  valid_from          DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  valid_to            DATETIME(6)    NOT NULL DEFAULT '9999-12-31 23:59:59',
  version             INT UNSIGNED   NOT NULL DEFAULT 0,
  deleted_at          DATETIME       DEFAULT NULL,
  creado_en           DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  actualizado_en      DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6)
                                     ON UPDATE CURRENT_TIMESTAMP(6),
  INDEX idx_pago   (pago_id),
  INDEX idx_estado (estado),
  CONSTRAINT fk_ref_pago    FOREIGN KEY (pago_id)   REFERENCES pagos(id),
  CONSTRAINT fk_ref_pedido  FOREIGN KEY (pedido_id) REFERENCES pedidos(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

CREATE TABLE reembolso_items (
  id                BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  reembolso_id      BIGINT UNSIGNED NOT NULL,
  detalle_pedido_id BIGINT UNSIGNED NOT NULL,
  cantidad_devuelta SMALLINT UNSIGNED NOT NULL DEFAULT 1,
  importe_linea     DECIMAL(12,2)  NOT NULL,
  motivo_linea      VARCHAR(255)   CHARACTER SET utf8mb4,
  CONSTRAINT fk_ri_reembolso FOREIGN KEY (reembolso_id)      REFERENCES reembolsos(id) ON DELETE CASCADE,
  CONSTRAINT fk_ri_detalle   FOREIGN KEY (detalle_pedido_id) REFERENCES detalle_pedido(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
-- ══════════════════════════════════════════════════════════════
-- [16] MATERIALIZED VIEWS
-- ══════════════════════════════════════════════════════════════

-- MV principal: catálogo con precio final (refresco c/15 min)
CREATE TABLE mv_catalogo_precios (
  producto_id      BIGINT UNSIGNED PRIMARY KEY,
  sku              VARCHAR(64),
  nombre           VARCHAR(255),
  categoria_id     BIGINT UNSIGNED,
  categoria_nombre VARCHAR(120),
  fabricante_nombre VARCHAR(255),
  pais_fabricacion CHAR(2),
  precio_original  DECIMAL(12,2),
  precio_final     DECIMAL(12,2),
  ahorro           DECIMAL(12,2),
  pct_descuento    DECIMAL(5,2),
  tiene_descuento  TINYINT(1),
  campana_nombre   VARCHAR(150),
  campana_fin      DATETIME,
  imagen_principal VARCHAR(500),
  puntuacion_media DECIMAL(3,2),
  total_resenas    INT UNSIGNED,
  stock_total      INT UNSIGNED,
  destacado        TINYINT(1),
  nuevo            TINYINT(1),
  calculado_en     DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_categoria   (categoria_id, precio_final),
  INDEX idx_precio      (precio_final),
  INDEX idx_descuento   (tiene_descuento, pct_descuento),
  INDEX idx_pais        (pais_fabricacion),
  INDEX idx_destacado   (destacado),
  INDEX idx_calculado   (calculado_en)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci
  COMMENT='MV catálogo: refresco automático cada 15 minutos.';

-- MV ventas por producto (refresco c/1h)
CREATE TABLE mv_ventas_producto (
  producto_id      BIGINT UNSIGNED PRIMARY KEY,
  nombre           VARCHAR(255),
  categoria        VARCHAR(50),
  total_unidades   INT UNSIGNED   NOT NULL DEFAULT 0,
  total_ingresos   DECIMAL(14,2)  NOT NULL DEFAULT 0.00,
  num_pedidos      INT UNSIGNED   NOT NULL DEFAULT 0,
  ultimo_pedido_en DATETIME,
  calculado_en     DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_ingresos   (total_ingresos),
  INDEX idx_calculado  (calculado_en)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci
  COMMENT='MV ventas: refresco automático cada 1 hora.';

-- ══════════════════════════════════════════════════════════════
-- [17] CACHÉ DE CONSULTAS — CONTROL EN BASE DE DATOS
--  Para APIs que necesitan TTL configurable sin Redis
--  (complementa a un cache externo, no lo sustituye)
-- ══════════════════════════════════════════════════════════════

CREATE TABLE query_cache (
  cache_key      VARCHAR(200)   NOT NULL PRIMARY KEY,
  cache_valor    LONGTEXT       CHARACTER SET utf8mb4 NOT NULL,
  hits           INT UNSIGNED   NOT NULL DEFAULT 0,
  ttl_segundos   INT UNSIGNED   NOT NULL DEFAULT 300,
  creado_en      DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  expira_en      DATETIME(6)    NOT NULL,
  INDEX idx_expira (expira_en)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci
  COMMENT='Cache de resultados de queries costosas con TTL configurable.';

-- ══════════════════════════════════════════════════════════════
-- [18] TRIGGERS DE SEGURIDAD Y PROTECCIÓN JUNIOR
--  Bloquean operaciones destructivas en tablas críticas.
--  Ningún usuario (ni admin) puede saltarse un trigger.
-- ══════════════════════════════════════════════════════════════

DELIMITER $$

-- ── PAGOS: inmutables ────────────────────────────────────────
CREATE TRIGGER trg_pagos_before_update
BEFORE UPDATE ON pagos FOR EACH ROW
BEGIN
  IF @_proc_pagos != 1 THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = '[SEGURIDAD] UPDATE directo en pagos prohibido. Usa sp_completar_pago.';
  END IF;
END$$

CREATE TRIGGER trg_pagos_before_delete
BEFORE DELETE ON pagos FOR EACH ROW
BEGIN
  SIGNAL SQLSTATE '45000'
    SET MESSAGE_TEXT = '[SEGURIDAD] DELETE en pagos PROHIBIDO. Los pagos son inmutables.';
END$$

-- ── PAGO_ESTADOS_LOG: append-only absoluto ───────────────────
CREATE TRIGGER trg_log_pago_before_update
BEFORE UPDATE ON pago_estados_log FOR EACH ROW
BEGIN
  SIGNAL SQLSTATE '45000'
    SET MESSAGE_TEXT = '[SEGURIDAD] pago_estados_log es append-only. UPDATE prohibido.';
END$$

CREATE TRIGGER trg_log_pago_before_delete
BEFORE DELETE ON pago_estados_log FOR EACH ROW
BEGIN
  SIGNAL SQLSTATE '45000'
    SET MESSAGE_TEXT = '[SEGURIDAD] pago_estados_log es append-only. DELETE prohibido.';
END$$

-- ── AUDITORÍA: nadie la toca ─────────────────────────────────
CREATE TRIGGER trg_auditoria_before_update
BEFORE UPDATE ON auditoria FOR EACH ROW
BEGIN
  SIGNAL SQLSTATE '45000'
    SET MESSAGE_TEXT = '[SEGURIDAD] La tabla auditoria es de solo escritura.';
END$$

CREATE TRIGGER trg_auditoria_before_delete
BEFORE DELETE ON auditoria FOR EACH ROW
BEGIN
  SIGNAL SQLSTATE '45000'
    SET MESSAGE_TEXT = '[SEGURIDAD] La tabla auditoria no se puede borrar.';
END$$

-- ── CUPONES_USO: append-only ─────────────────────────────────
CREATE TRIGGER trg_cupones_uso_before_update
BEFORE UPDATE ON cupones_uso FOR EACH ROW
BEGIN
  SIGNAL SQLSTATE '45000'
    SET MESSAGE_TEXT = '[SEGURIDAD] cupones_uso es append-only. UPDATE prohibido.';
END$$

CREATE TRIGGER trg_cupones_uso_before_delete
BEFORE DELETE ON cupones_uso FOR EACH ROW
BEGIN
  SIGNAL SQLSTATE '45000'
    SET MESSAGE_TEXT = '[SEGURIDAD] cupones_uso no se puede borrar.';
END$$

-- ── PEDIDOS: no se borran físicamente ────────────────────────
CREATE TRIGGER trg_pedidos_before_delete
BEFORE DELETE ON pedidos FOR EACH ROW
BEGIN
  SIGNAL SQLSTATE '45000'
    SET MESSAGE_TEXT = '[JUNIOR] No hagas DELETE en pedidos. Usa sp_soft_delete_seguro.';
END$$

-- ── PRODUCTOS: guardar historial antes de cambiar precio ─────
CREATE TRIGGER trg_productos_before_update
BEFORE UPDATE ON productos FOR EACH ROW
BEGIN
  IF OLD.precio <> NEW.precio THEN
    INSERT INTO productos_historial
      (producto_id, sku, nombre, precio, valid_from, valid_to, version)
    VALUES
      (OLD.id, OLD.sku, OLD.nombre, OLD.precio,
       OLD.valid_from, NOW(6), OLD.version);
    SET NEW.valid_from = NOW(6);
  END IF;
  IF OLD.deleted_at IS NULL AND NEW.deleted_at IS NOT NULL THEN
    INSERT INTO auditoria
      (tabla, fila_id, accion, campo, valor_anterior, valor_nuevo)
    VALUES ('productos', OLD.id, 'DELETE', 'deleted_at', NULL, CAST(NEW.deleted_at AS CHAR));
  END IF;
END$$

-- ── AUDITAR cambio de estado en pedidos ──────────────────────
CREATE TRIGGER trg_pedidos_after_update
AFTER UPDATE ON pedidos FOR EACH ROW
BEGIN
  IF OLD.estado <> NEW.estado THEN
    INSERT INTO auditoria
      (tabla, fila_id, accion, campo, valor_anterior, valor_nuevo)
    VALUES ('pedidos', NEW.id, 'UPDATE', 'estado', OLD.estado, NEW.estado);
  END IF;
END$$

-- ── AUDITAR reembolsos ────────────────────────────────────────
CREATE TRIGGER trg_reembolsos_after_update
AFTER UPDATE ON reembolsos FOR EACH ROW
BEGIN
  IF OLD.estado <> NEW.estado THEN
    INSERT INTO auditoria
      (tabla, fila_id, accion, campo, valor_anterior, valor_nuevo, usuario_db)
    VALUES ('reembolsos', NEW.id, 'UPDATE', 'estado', OLD.estado, NEW.estado, CURRENT_USER());
  END IF;
END$$

-- ── RECALCULAR puntuación media tras reseña ──────────────────
CREATE TRIGGER trg_resenas_after_insert
AFTER INSERT ON resenas FOR EACH ROW
BEGIN
  UPDATE productos SET
    puntuacion_media = (SELECT ROUND(AVG(puntuacion),2) FROM resenas
                        WHERE producto_id = NEW.producto_id
                          AND estado = 'publicada' AND deleted_at IS NULL),
    total_resenas    = (SELECT COUNT(*) FROM resenas
                        WHERE producto_id = NEW.producto_id
                          AND estado = 'publicada' AND deleted_at IS NULL)
  WHERE id = NEW.producto_id;
END$$

-- ── AUDITAR descuentos ────────────────────────────────────────
CREATE TRIGGER trg_prod_desc_after_insert
AFTER INSERT ON producto_descuentos FOR EACH ROW
BEGIN
  INSERT INTO auditoria (tabla, fila_id, accion, campo, valor_anterior, valor_nuevo)
  VALUES ('producto_descuentos', NEW.id, 'INSERT', 'precio_rebajado',
          CAST(NEW.precio_original AS CHAR), CAST(NEW.precio_rebajado AS CHAR));
END$$

DELIMITER ;

-- ══════════════════════════════════════════════════════════════
-- [19] STORED PROCEDURES — ÚNICO PUNTO DE ENTRADA PARA OPERACIONES
-- ══════════════════════════════════════════════════════════════

DELIMITER $$

-- ── sp_completar_pago ─────────────────────────────────────────
CREATE PROCEDURE sp_completar_pago(
  IN  p_pago_id        BIGINT UNSIGNED,
  IN  p_pedido_id      BIGINT UNSIGNED,
  IN  p_estado_nuevo   VARCHAR(30),
  IN  p_ref_psp        VARCHAR(255),
  IN  p_ip             VARCHAR(45),
  OUT p_resultado      VARCHAR(200)
)
BEGIN
  DECLARE v_estado_actual VARCHAR(30);
  DECLARE v_version       INT UNSIGNED;
  DECLARE v_importe       DECIMAL(12,2);

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    SET @_proc_pagos = NULL;
    ROLLBACK;
    SET p_resultado = 'ERROR: transacción revertida.';
  END;

  IF p_estado_nuevo NOT IN ('autorizado','capturado','rechazado') THEN
    SET p_resultado = 'ERROR: estado no válido.';
    LEAVE sp_completar_pago;
  END IF;

  SELECT estado, version, importe_total
    INTO v_estado_actual, v_version, v_importe
  FROM pagos WHERE id = p_pago_id AND pedido_id = p_pedido_id LIMIT 1;

  IF v_estado_actual IS NULL THEN
    SET p_resultado = 'ERROR: pago no encontrado.';
    LEAVE sp_completar_pago;
  END IF;

  IF NOT (
       (v_estado_actual = 'iniciado'   AND p_estado_nuevo IN ('autorizado','rechazado'))
    OR (v_estado_actual = 'autorizado' AND p_estado_nuevo = 'capturado')
  ) THEN
    SET p_resultado = CONCAT('ERROR: transición inválida de ', v_estado_actual, ' a ', p_estado_nuevo);
    LEAVE sp_completar_pago;
  END IF;

  SET @_proc_pagos = 1;
  START TRANSACTION;

    UPDATE pagos SET
      estado        = p_estado_nuevo,
      referencia_psp = p_ref_psp,
      version       = version + 1,
      valid_from    = NOW(6)
    WHERE id = p_pago_id AND version = v_version;  -- Optimistic Locking

    IF ROW_COUNT() = 0 THEN
      ROLLBACK;
      SET @_proc_pagos = NULL;
      SET p_resultado = 'ERROR: conflicto de versión. Reintente.';
      LEAVE sp_completar_pago;
    END IF;

    INSERT INTO pago_estados_log
      (pago_id, estado_anterior, estado_nuevo, importe_afectado, referencia_psp, motivo, ip_origen)
    VALUES (p_pago_id, v_estado_actual, p_estado_nuevo, v_importe, p_ref_psp,
            'sp_completar_pago', p_ip);

    IF p_estado_nuevo = 'capturado' THEN
      UPDATE pedidos SET estado = 'confirmado', version = version + 1
      WHERE id = p_pedido_id AND estado = 'pendiente';

      UPDATE stock s
        INNER JOIN detalle_pedido dp ON dp.producto_id = s.producto_id
      SET s.cantidad = s.cantidad - dp.cantidad, s.version = s.version + 1
      WHERE dp.pedido_id = p_pedido_id AND s.cantidad >= dp.cantidad;

      IF ROW_COUNT() < (SELECT COUNT(*) FROM detalle_pedido WHERE pedido_id = p_pedido_id) THEN
        ROLLBACK;
        SET @_proc_pagos = NULL;
        SET p_resultado = 'ERROR: stock insuficiente.';
        LEAVE sp_completar_pago;
      END IF;
    END IF;

    IF p_estado_nuevo = 'rechazado' THEN
      UPDATE pedidos SET estado = 'cancelado', version = version + 1 WHERE id = p_pedido_id;
    END IF;

    INSERT INTO auditoria (tabla, fila_id, accion, campo, valor_anterior, valor_nuevo, ip)
    VALUES ('pagos', p_pago_id, 'UPDATE', 'estado', v_estado_actual, p_estado_nuevo, p_ip);

  COMMIT;
  SET @_proc_pagos = NULL;
  SET p_resultado = CONCAT('OK: pago ', p_pago_id, ' -> ', p_estado_nuevo);
END$$

-- ── sp_solicitar_reembolso ────────────────────────────────────
CREATE PROCEDURE sp_solicitar_reembolso(
  IN  p_pago_id      BIGINT UNSIGNED,
  IN  p_pedido_id    BIGINT UNSIGNED,
  IN  p_cliente_id   BIGINT UNSIGNED,
  IN  p_motivo       VARCHAR(50),
  IN  p_descripcion  VARCHAR(500),
  IN  p_importe      DECIMAL(12,2),
  OUT p_reembolso_id BIGINT UNSIGNED,
  OUT p_resultado    VARCHAR(200)
)
BEGIN
  DECLARE v_estado_pago   VARCHAR(30);
  DECLARE v_importe_total DECIMAL(12,2);
  DECLARE v_ya_reembolsado DECIMAL(12,2);

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN ROLLBACK; SET p_resultado = 'ERROR: excepción al crear reembolso.'; END;

  SELECT estado, importe_total INTO v_estado_pago, v_importe_total
  FROM pagos WHERE id = p_pago_id AND pedido_id = p_pedido_id LIMIT 1;

  IF v_estado_pago NOT IN ('capturado','reembolso_parcial') THEN
    SET p_resultado = CONCAT('ERROR: estado de pago no reembolsable: ', IFNULL(v_estado_pago,'null'));
    LEAVE sp_solicitar_reembolso;
  END IF;

  SELECT COALESCE(SUM(importe_aprobado),0) INTO v_ya_reembolsado
  FROM reembolsos WHERE pago_id = p_pago_id AND estado IN ('aprobado','procesado');

  IF (v_ya_reembolsado + p_importe) > v_importe_total THEN
    SET p_resultado = CONCAT('ERROR: importe supera el disponible. Disponible: ',
                             (v_importe_total - v_ya_reembolsado));
    LEAVE sp_solicitar_reembolso;
  END IF;

  START TRANSACTION;
    INSERT INTO reembolsos
      (pago_id, pedido_id, motivo, descripcion, importe_solicitado, estado, solicitado_por)
    VALUES (p_pago_id, p_pedido_id, p_motivo, p_descripcion, p_importe, 'solicitado', p_cliente_id);
    SET p_reembolso_id = LAST_INSERT_ID();
    INSERT INTO auditoria (tabla, fila_id, accion, campo, valor_anterior, valor_nuevo)
    VALUES ('reembolsos', p_reembolso_id, 'INSERT', 'estado', NULL, 'solicitado');
  COMMIT;
  SET p_resultado = CONCAT('OK: reembolso ', p_reembolso_id, ' creado.');
END$$

-- ── sp_procesar_reembolso ─────────────────────────────────────
CREATE PROCEDURE sp_procesar_reembolso(
  IN  p_reembolso_id    BIGINT UNSIGNED,
  IN  p_importe_aprobado DECIMAL(12,2),
  IN  p_ref_psp         VARCHAR(255),
  IN  p_admin_id        BIGINT UNSIGNED,
  IN  p_ip              VARCHAR(45),
  OUT p_resultado       VARCHAR(200)
)
BEGIN
  DECLARE v_pago_id        BIGINT UNSIGNED;
  DECLARE v_pedido_id      BIGINT UNSIGNED;
  DECLARE v_estado_ref     VARCHAR(30);
  DECLARE v_ver_ref        INT UNSIGNED;
  DECLARE v_ver_pago       INT UNSIGNED;
  DECLARE v_importe_total  DECIMAL(12,2);
  DECLARE v_ya_reembolsado DECIMAL(12,2);
  DECLARE v_estado_pago_nuevo VARCHAR(30);

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    SET @_proc_pagos = NULL;
    ROLLBACK;
    SET p_resultado = 'ERROR: excepción procesando reembolso.';
  END;

  SELECT pago_id, pedido_id, estado, version
    INTO v_pago_id, v_pedido_id, v_estado_ref, v_ver_ref
  FROM reembolsos WHERE id = p_reembolso_id AND deleted_at IS NULL LIMIT 1;

  IF v_pago_id IS NULL THEN
    SET p_resultado = 'ERROR: reembolso no encontrado.';
    LEAVE sp_procesar_reembolso;
  END IF;

  SELECT importe_total, version INTO v_importe_total, v_ver_pago FROM pagos WHERE id = v_pago_id;
  SELECT COALESCE(SUM(importe_aprobado),0) INTO v_ya_reembolsado
  FROM reembolsos WHERE pago_id = v_pago_id AND estado = 'procesado';

  SET v_estado_pago_nuevo = IF((v_ya_reembolsado + p_importe_aprobado) >= v_importe_total,
                                'reembolsado', 'reembolso_parcial');

  SET @_proc_pagos = 1;
  START TRANSACTION;

    UPDATE reembolsos SET
      estado = 'procesado', importe_aprobado = p_importe_aprobado,
      referencia_psp_ref = p_ref_psp, aprobado_por = p_admin_id,
      version = version + 1
    WHERE id = p_reembolso_id AND version = v_ver_ref;

    IF ROW_COUNT() = 0 THEN
      ROLLBACK; SET @_proc_pagos = NULL;
      SET p_resultado = 'ERROR: conflicto de versión en reembolso.';
      LEAVE sp_procesar_reembolso;
    END IF;

    UPDATE pagos SET estado = v_estado_pago_nuevo, version = version + 1, valid_from = NOW(6)
    WHERE id = v_pago_id AND version = v_ver_pago;

    IF ROW_COUNT() = 0 THEN
      ROLLBACK; SET @_proc_pagos = NULL;
      SET p_resultado = 'ERROR: conflicto de versión en pago.';
      LEAVE sp_procesar_reembolso;
    END IF;

    INSERT INTO pago_estados_log
      (pago_id, estado_anterior, estado_nuevo, importe_afectado, referencia_psp, motivo, ip_origen)
    VALUES (v_pago_id, 'capturado', v_estado_pago_nuevo, p_importe_aprobado, p_ref_psp,
            CONCAT('Reembolso ID:', p_reembolso_id), p_ip);

    IF v_estado_pago_nuevo = 'reembolsado' THEN
      UPDATE pedidos SET estado = 'devuelto', version = version + 1 WHERE id = v_pedido_id;
    END IF;

    INSERT INTO auditoria (tabla, fila_id, accion, campo, valor_anterior, valor_nuevo, ip)
    VALUES ('reembolsos', p_reembolso_id, 'UPDATE', 'estado', v_estado_ref, 'procesado', p_ip),
           ('pagos', v_pago_id, 'UPDATE', 'estado', 'capturado', v_estado_pago_nuevo, p_ip);
  COMMIT;
  SET @_proc_pagos = NULL;
  SET p_resultado = CONCAT('OK: reembolso procesado. Pago -> ', v_estado_pago_nuevo);
END$$

-- ── sp_soft_delete_seguro ─────────────────────────────────────
CREATE PROCEDURE sp_soft_delete_seguro(
  IN  p_tabla      VARCHAR(64),
  IN  p_fila_id    BIGINT UNSIGNED,
  IN  p_usuario_id BIGINT UNSIGNED,
  IN  p_motivo     VARCHAR(255),
  IN  p_ip         VARCHAR(45),
  OUT p_resultado  VARCHAR(200)
)
BEGIN
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN ROLLBACK; SET p_resultado = 'ERROR: excepción en soft delete.'; END;

  IF p_tabla IN ('pagos','pago_estados_log','auditoria','pago_cuotas','cupones_uso') THEN
    SET p_resultado = CONCAT('PROHIBIDO: ', p_tabla, ' no admite ningún tipo de borrado.');
    LEAVE sp_soft_delete_seguro;
  END IF;

  IF p_tabla NOT IN ('productos','ropa','alimentos_deportivos','clientes','clientes_privado',
                     'direcciones','pedidos','reembolsos','medios_pago','proveedores',
                     'stock','cupones','fabricantes','resenas') THEN
    SET p_resultado = CONCAT('ERROR: tabla no reconocida: ', p_tabla);
    LEAVE sp_soft_delete_seguro;
  END IF;

  IF CHAR_LENGTH(TRIM(IFNULL(p_motivo,''))) < 5 THEN
    SET p_resultado = 'ERROR: motivo obligatorio (mín. 5 caracteres).';
    LEAVE sp_soft_delete_seguro;
  END IF;

  START TRANSACTION;
    SET @_dyn = CONCAT('UPDATE `', p_tabla, '` SET deleted_at=NOW(), version=version+1 ',
                       'WHERE id=', p_fila_id, ' AND deleted_at IS NULL');
    PREPARE stmt FROM @_dyn;
    EXECUTE stmt;
    DEALLOCATE PREPARE stmt;

    IF ROW_COUNT() = 0 THEN
      ROLLBACK;
      SET p_resultado = 'AVISO: fila no encontrada o ya borrada.';
      LEAVE sp_soft_delete_seguro;
    END IF;

    INSERT INTO auditoria (tabla, fila_id, accion, campo, valor_anterior, valor_nuevo, usuario_app_id, ip)
    VALUES (p_tabla, p_fila_id, 'DELETE', 'deleted_at', NULL, NOW(), p_usuario_id, p_ip);
  COMMIT;
  SET p_resultado = CONCAT('OK: soft delete en ', p_tabla, ' id=', p_fila_id);
END$$

-- ── sp_refresh_mv_catalogo ────────────────────────────────────
CREATE PROCEDURE sp_refresh_mv_catalogo()
BEGIN
  REPLACE INTO mv_catalogo_precios
  SELECT
    p.id, p.sku, p.nombre, p.categoria_id, cat.nombre,
    fab.nombre_comercial, p.pais_fabricacion, p.precio,
    COALESCE(pd.precio_rebajado, p.precio),
    COALESCE(pd.ahorro, 0),
    COALESCE(pd.pct_descuento, 0),
    IF(pd.id IS NOT NULL, 1, 0),
    camp.nombre, camp.fin,
    img.url_medium,
    p.puntuacion_media, p.total_resenas,
    COALESCE(SUM(s.disponible), 0),
    p.destacado, p.nuevo, NOW(6)
  FROM productos p
  LEFT JOIN categorias          cat  ON cat.id  = p.categoria_id
  LEFT JOIN fabricantes         fab  ON fab.id  = p.fabricante_id
  LEFT JOIN producto_imagenes   img  ON img.producto_id = p.id AND img.es_principal = 1 AND img.deleted_at IS NULL
  LEFT JOIN producto_descuentos pd   ON pd.producto_id  = p.id
  LEFT JOIN reglas_descuento    rd   ON rd.id = pd.regla_id AND rd.activa = 1
  LEFT JOIN campanas_descuento  camp ON camp.id = rd.campana_id AND camp.activa = 1
                                     AND NOW() BETWEEN camp.inicio AND camp.fin
  LEFT JOIN stock               s    ON s.producto_id = p.id
  WHERE p.deleted_at IS NULL
  GROUP BY p.id, p.sku, p.nombre, p.categoria_id, cat.nombre,
           fab.nombre_comercial, p.pais_fabricacion, p.precio,
           pd.precio_rebajado, pd.ahorro, pd.pct_descuento, pd.id,
           camp.nombre, camp.fin, img.url_medium,
           p.puntuacion_media, p.total_resenas, p.destacado, p.nuevo;
END$$

-- ── sp_refresh_mv_ventas ──────────────────────────────────────
CREATE PROCEDURE sp_refresh_mv_ventas()
BEGIN
  REPLACE INTO mv_ventas_producto
  SELECT
    p.id, p.nombre, p.categoria,
    COALESCE(SUM(dp.cantidad), 0),
    COALESCE(SUM(dp.subtotal), 0),
    COUNT(DISTINCT pe.id),
    MAX(pe.creado_en), NOW(6)
  FROM productos p
  LEFT JOIN detalle_pedido dp ON dp.producto_id = p.id
  LEFT JOIN pedidos pe ON pe.id = dp.pedido_id
    AND pe.deleted_at IS NULL
    AND pe.estado NOT IN ('cancelado','devuelto')
  WHERE p.deleted_at IS NULL
  GROUP BY p.id, p.nombre, p.categoria;
END$$

-- ── sp_check_rate_limit ───────────────────────────────────────
CREATE PROCEDURE sp_check_rate_limit(
  IN  p_regla_nombre VARCHAR(80),
  IN  p_clave        VARCHAR(150),
  OUT p_permitido    TINYINT,
  OUT p_mensaje      VARCHAR(200)
)
BEGIN
  DECLARE v_regla_id       BIGINT UNSIGNED;
  DECLARE v_max            INT UNSIGNED;
  DECLARE v_ventana        INT UNSIGNED;
  DECLARE v_bloqueo        INT UNSIGNED;
  DECLARE v_bloqueado_hasta DATETIME(6);
  DECLARE v_ventana_inicio  DATETIME(6);
  DECLARE v_peticiones      INT UNSIGNED;

  SELECT id, max_peticiones, ventana_segundos, bloqueo_segundos
    INTO v_regla_id, v_max, v_ventana, v_bloqueo
  FROM rate_limit_reglas WHERE nombre = p_regla_nombre AND activa = 1 LIMIT 1;

  IF v_regla_id IS NULL THEN
    SET p_permitido = 1; SET p_mensaje = 'OK: regla no configurada.';
    LEAVE sp_check_rate_limit;
  END IF;

  -- Comprobar bloqueo activo
  SELECT bloqueado_hasta INTO v_bloqueado_hasta
  FROM rate_limit_log
  WHERE regla_id = v_regla_id AND clave = p_clave
    AND bloqueado_hasta > NOW(6)
  LIMIT 1;

  IF v_bloqueado_hasta IS NOT NULL THEN
    SET p_permitido = 0;
    SET p_mensaje = CONCAT('BLOQUEADO hasta ', v_bloqueado_hasta);
    LEAVE sp_check_rate_limit;
  END IF;

  SET v_ventana_inicio = DATE_SUB(NOW(6), INTERVAL v_ventana SECOND);

  SELECT peticiones INTO v_peticiones
  FROM rate_limit_log
  WHERE regla_id = v_regla_id AND clave = p_clave
    AND ventana_inicio >= v_ventana_inicio
  LIMIT 1;

  IF v_peticiones IS NULL THEN
    INSERT INTO rate_limit_log (regla_id, clave, peticiones, ventana_inicio)
    VALUES (v_regla_id, p_clave, 1, NOW(6))
    ON DUPLICATE KEY UPDATE peticiones = peticiones + 1;
    SET p_permitido = 1; SET p_mensaje = 'OK';
  ELSEIF v_peticiones >= v_max THEN
    UPDATE rate_limit_log
    SET bloqueado_hasta = DATE_ADD(NOW(6), INTERVAL v_bloqueo SECOND)
    WHERE regla_id = v_regla_id AND clave = p_clave;
    SET p_permitido = 0;
    SET p_mensaje = CONCAT('RATE LIMIT: demasiadas peticiones. Bloqueado ', v_bloqueo, 's.');
  ELSE
    UPDATE rate_limit_log SET peticiones = peticiones + 1
    WHERE regla_id = v_regla_id AND clave = p_clave;
    SET p_permitido = 1; SET p_mensaje = 'OK';
  END IF;
END$$

-- ── sp_registrar_snapshot (DevOps) ───────────────────────────
CREATE PROCEDURE sp_registrar_snapshot(
  IN  p_tipo        VARCHAR(30),
  IN  p_version_app VARCHAR(30),
  IN  p_descripcion VARCHAR(500),
  IN  p_ruta        VARCHAR(500),
  IN  p_checksum    CHAR(64),
  IN  p_tamano      BIGINT UNSIGNED,
  OUT p_snapshot_id BIGINT UNSIGNED
)
BEGIN
  INSERT INTO devops_snapshots
    (tipo, version_app, descripcion, ruta_fichero, checksum_sha256, tamano_bytes, estado)
  VALUES (p_tipo, p_version_app, p_descripcion, p_ruta, p_checksum, p_tamano, 'completado');
  SET p_snapshot_id = LAST_INSERT_ID();
  INSERT INTO auditoria (tabla, fila_id, accion, campo, valor_nuevo)
  VALUES ('devops_snapshots', p_snapshot_id, 'INSERT', 'tipo', p_tipo);
END$$

-- ── sp_registrar_migracion ────────────────────────────────────
CREATE PROCEDURE sp_registrar_migracion(
  IN  p_version    VARCHAR(30),
  IN  p_nombre     VARCHAR(200),
  IN  p_checksum   CHAR(64),
  IN  p_sql_up     LONGTEXT,
  IN  p_sql_down   LONGTEXT,
  IN  p_duracion   INT UNSIGNED,
  OUT p_resultado  VARCHAR(200)
)
BEGIN
  INSERT INTO devops_migraciones
    (version, nombre, checksum, estado, aplicada_en, ejecutada_por, sql_up, sql_down, duracion_ms)
  VALUES
    (p_version, p_nombre, p_checksum, 'aplicada', NOW(), CURRENT_USER(), p_sql_up, p_sql_down, p_duracion);
  SET p_resultado = CONCAT('OK: migración ', p_version, ' registrada.');
END$$

DELIMITER ;

-- ══════════════════════════════════════════════════════════════
-- [20] EVENTOS PROGRAMADOS
-- ══════════════════════════════════════════════════════════════

CREATE EVENT IF NOT EXISTS ev_refresh_catalogo
  ON SCHEDULE EVERY 15 MINUTE
  DO CALL sp_refresh_mv_catalogo();

CREATE EVENT IF NOT EXISTS ev_refresh_ventas
  ON SCHEDULE EVERY 1 HOUR
  DO CALL sp_refresh_mv_ventas();

-- Limpiar rate_limit_log expirado (cada 10 min)
CREATE EVENT IF NOT EXISTS ev_clean_rate_limit
  ON SCHEDULE EVERY 10 MINUTE
  DO DELETE FROM rate_limit_log
     WHERE ventana_inicio < DATE_SUB(NOW(), INTERVAL 1 HOUR)
       AND (bloqueado_hasta IS NULL OR bloqueado_hasta < NOW());

-- Limpiar query_cache expirada (cada 5 min)
CREATE EVENT IF NOT EXISTS ev_clean_query_cache
  ON SCHEDULE EVERY 5 MINUTE
  DO DELETE FROM query_cache WHERE expira_en < NOW(6);

-- ══════════════════════════════════════════════════════════════
-- [21] VISTAS DE ACCESO CONTROLADO
-- ══════════════════════════════════════════════════════════════

-- Vista para ec_junior: catálogo sin PII, sin financiero
CREATE OR REPLACE VIEW v_junior_productos AS
SELECT
  p.id, p.sku, p.nombre, p.categoria,
  p.precio, p.puntuacion_media, p.total_resenas,
  p.destacado, p.nuevo,
  cat.nombre AS categoria_nombre,
  img.url_medium AS imagen,
  s_total.stock_disponible
FROM productos p
LEFT JOIN categorias cat ON cat.id = p.categoria_id
LEFT JOIN producto_imagenes img ON img.producto_id = p.id AND img.es_principal = 1
LEFT JOIN (
  SELECT producto_id, SUM(disponible) AS stock_disponible
  FROM stock GROUP BY producto_id
) s_total ON s_total.producto_id = p.id
WHERE p.deleted_at IS NULL;

-- Vista estado de pagos (sin referencia_psp)
CREATE OR REPLACE VIEW v_estado_pagos AS
SELECT
  p.id AS pago_id, p.pedido_id, p.estado AS estado_actual,
  p.importe_total, p.moneda, tp.nombre AS tipo_pago,
  p.creado_en,
  (SELECT l.estado_nuevo FROM pago_estados_log l
   WHERE l.pago_id = p.id ORDER BY l.registrado_en DESC LIMIT 1) AS ultimo_estado_log
FROM pagos p
JOIN tipo_pagos tp ON tp.id = p.tipo_pago_id;

-- Vista para stock seguro (sin datos de proveedor)
CREATE OR REPLACE VIEW v_stock_publico AS
SELECT
  s.producto_id, p.nombre, p.sku,
  SUM(s.disponible) AS stock_disponible,
  CASE
    WHEN SUM(s.disponible) = 0  THEN 'agotado'
    WHEN SUM(s.disponible) < 5  THEN 'pocas_unidades'
    ELSE 'disponible'
  END AS estado_stock
FROM stock s
JOIN productos p ON p.id = s.producto_id AND p.deleted_at IS NULL
GROUP BY s.producto_id, p.nombre, p.sku;

-- ══════════════════════════════════════════════════════════════
-- [22] PERMISOS FINALES
-- ══════════════════════════════════════════════════════════════

-- ec_reader: solo lectura en vistas y MVs
GRANT SELECT ON ecommerce.v_junior_productos    TO 'ec_reader'@'%';
GRANT SELECT ON ecommerce.v_estado_pagos        TO 'ec_reader'@'%';
GRANT SELECT ON ecommerce.v_stock_publico       TO 'ec_reader'@'%';
GRANT SELECT ON ecommerce.mv_catalogo_precios   TO 'ec_reader'@'%';
GRANT SELECT ON ecommerce.mv_ventas_producto    TO 'ec_reader'@'%';

-- ec_junior: solo vistas seguras, sin PII
GRANT SELECT ON ecommerce.v_junior_productos    TO 'ec_junior'@'%';
GRANT SELECT ON ecommerce.v_stock_publico       TO 'ec_junior'@'%';
GRANT SELECT ON ecommerce.categorias            TO 'ec_junior'@'%';
GRANT SELECT ON ecommerce.tags                  TO 'ec_junior'@'%';

-- ec_app: operaciones de negocio solo via procedures
GRANT SELECT ON ecommerce.mv_catalogo_precios   TO 'ec_app'@'%';
GRANT SELECT ON ecommerce.v_estado_pagos        TO 'ec_app'@'%';
GRANT SELECT ON ecommerce.v_stock_publico       TO 'ec_app'@'%';
GRANT SELECT, INSERT, UPDATE ON ecommerce.clientes         TO 'ec_app'@'%';
GRANT SELECT, INSERT, UPDATE ON ecommerce.clientes_privado TO 'ec_app'@'%';
GRANT SELECT, INSERT, UPDATE ON ecommerce.direcciones      TO 'ec_app'@'%';
GRANT SELECT, INSERT, UPDATE ON ecommerce.pedidos          TO 'ec_app'@'%';
GRANT SELECT, INSERT         ON ecommerce.detalle_pedido   TO 'ec_app'@'%';
GRANT SELECT                 ON ecommerce.pagos            TO 'ec_app'@'%';
GRANT SELECT                 ON ecommerce.medios_pago      TO 'ec_app'@'%';
GRANT SELECT                 ON ecommerce.productos        TO 'ec_app'@'%';
GRANT SELECT                 ON ecommerce.campanas_descuento TO 'ec_app'@'%';
GRANT SELECT                 ON ecommerce.cupones          TO 'ec_app'@'%';
GRANT INSERT                 ON ecommerce.cupones_uso      TO 'ec_app'@'%';
GRANT SELECT, INSERT         ON ecommerce.resenas          TO 'ec_app'@'%';
GRANT EXECUTE ON PROCEDURE ecommerce.sp_completar_pago      TO 'ec_app'@'%';
GRANT EXECUTE ON PROCEDURE ecommerce.sp_solicitar_reembolso TO 'ec_app'@'%';
GRANT EXECUTE ON PROCEDURE ecommerce.sp_soft_delete_seguro  TO 'ec_app'@'%';
GRANT EXECUTE ON PROCEDURE ecommerce.sp_check_rate_limit    TO 'ec_app'@'%';

-- ec_pago: solo procedures de pago
GRANT EXECUTE ON PROCEDURE ecommerce.sp_completar_pago      TO 'ec_pago'@'%';
GRANT EXECUTE ON PROCEDURE ecommerce.sp_procesar_reembolso  TO 'ec_pago'@'%';
GRANT SELECT  ON ecommerce.pagos                            TO 'ec_pago'@'%';
GRANT SELECT  ON ecommerce.pago_estados_log                 TO 'ec_pago'@'%';

-- ec_admin: gestión completa sin DROP ni DELETE físico
GRANT SELECT, INSERT, UPDATE ON ecommerce.*                 TO 'ec_admin'@'localhost';
GRANT EXECUTE ON ecommerce.*                                TO 'ec_admin'@'localhost';

-- ec_devops: solo procedures de infraestructura
GRANT EXECUTE ON PROCEDURE ecommerce.sp_registrar_snapshot   TO 'ec_devops'@'localhost';
GRANT EXECUTE ON PROCEDURE ecommerce.sp_registrar_migracion  TO 'ec_devops'@'localhost';
GRANT SELECT  ON ecommerce.devops_snapshots                  TO 'ec_devops'@'localhost';
GRANT SELECT  ON ecommerce.devops_migraciones                TO 'ec_devops'@'localhost';

FLUSH PRIVILEGES;

-- ══════════════════════════════════════════════════════════════
-- [23] CONSULTAS OPTIMIZADAS (documentadas)
-- ══════════════════════════════════════════════════════════════

-- Q1 · CATÁLOGO POR CATEGORÍA — usa covering index + MV
-- SELECT producto_id, nombre, precio_final, pct_descuento, imagen_principal, stock_total
-- FROM mv_catalogo_precios
-- WHERE categoria_id = ? AND stock_total > 0
-- ORDER BY precio_final ASC LIMIT 20 OFFSET ?;

-- Q2 · DETALLE PRODUCTO con JSON_ARRAYAGG (sin N+1)
-- SELECT p.id, p.sku, p.nombre, p.descripcion_larga,
--        f.nombre_comercial, pa_fab.nombre AS pais_fab,
--        JSON_ARRAYAGG(JSON_OBJECT('url',img.url_medium,'alt',img.alt_text)
--                      ORDER BY img.posicion) AS imagenes,
--        JSON_ARRAYAGG(JSON_OBJECT('slug',t.slug,'nombre',t.nombre)) AS tags
-- FROM productos p
-- LEFT JOIN fabricantes f ON f.id = p.fabricante_id
-- LEFT JOIN paises pa_fab ON pa_fab.codigo = p.pais_fabricacion
-- LEFT JOIN producto_imagenes img ON img.producto_id = p.id AND img.deleted_at IS NULL
-- LEFT JOIN producto_tags pt ON pt.producto_id = p.id
-- LEFT JOIN tags t ON t.id = pt.tag_id
-- WHERE p.id = ? AND p.deleted_at IS NULL
-- GROUP BY p.id, f.nombre_comercial, pa_fab.nombre;

-- Q3 · REBAJAS ACTIVAS — usa idx_descuento en MV
-- SELECT producto_id, nombre, precio_original, precio_final, pct_descuento, campana_nombre
-- FROM mv_catalogo_precios
-- WHERE tiene_descuento = 1 AND stock_total > 0
-- ORDER BY pct_descuento DESC LIMIT 40;

-- Q4 · VALIDAR CUPÓN — usa idx_codigo (O log n)
-- CALL sp_check_rate_limit('aplicar_cupon', ?, @ok, @msg);
-- SELECT c.id, rd.tipo_descuento, rd.valor, rd.minimo_importe
-- FROM cupones c JOIN reglas_descuento rd ON rd.id = c.regla_id AND rd.activa = 1
-- JOIN campanas_descuento camp ON camp.id = rd.campana_id AND camp.activa = 1
--   AND NOW() BETWEEN camp.inicio AND camp.fin
-- WHERE c.codigo = ? AND c.activo = 1 AND NOW() BETWEEN c.inicio AND c.fin
--   AND c.deleted_at IS NULL
--   AND (c.usos_maximos IS NULL OR c.usos_actuales < c.usos_maximos)
--   AND (c.cliente_id IS NULL OR c.cliente_id = ?) LIMIT 1;

-- Q5 · HISTORIAL DE PRECIOS (Temporal Table)
-- SELECT version, precio, valid_from, valid_to,
--        TIMESTAMPDIFF(DAY, valid_from, valid_to) AS dias_vigente
-- FROM productos_historial WHERE producto_id = ? ORDER BY valid_from DESC;

-- Q6 · RANKING VENTAS + PRECIO FINAL (dos MVs unidas)
-- SELECT v.producto_id, v.nombre, v.total_unidades, v.total_ingresos,
--        c.precio_final, c.pct_descuento
-- FROM mv_ventas_producto v JOIN mv_catalogo_precios c ON c.producto_id = v.producto_id
-- WHERE v.categoria = ? ORDER BY v.total_ingresos DESC LIMIT 10;

-- Q7 · PRODUCTOS POR PAÍS — idx_pais en MV
-- SELECT mc.producto_id, mc.nombre, mc.fabricante_nombre, mc.precio_final
-- FROM mv_catalogo_precios mc JOIN paises pa ON pa.codigo = mc.pais_fabricacion
-- WHERE mc.pais_fabricacion = 'ES' AND mc.stock_total > 0
-- ORDER BY mc.puntuacion_media DESC LIMIT 20;

-- Q8 · ESTADO FINANCIERO DE UN PEDIDO (auditoria incluida)
-- SELECT pe.id, pe.estado, pe.total,
--        pa.estado AS estado_pago, pa.importe_total,
--        tp.nombre AS tipo_pago,
--        r.estado AS estado_reembolso, r.importe_aprobado
-- FROM pedidos pe
-- LEFT JOIN pagos pa ON pa.pedido_id = pe.id
-- LEFT JOIN tipo_pagos tp ON tp.id = pa.tipo_pago_id
-- LEFT JOIN reembolsos r ON r.pedido_id = pe.id
-- WHERE pe.id = ? AND pe.deleted_at IS NULL;

-- ══════════════════════════════════════════════════════════════
-- FIN DEL SCHEMA COMPLETO v4.0
-- ══════════════════════════════════════════════════════════════