-- ============================================================
--  E-COMMERCE DATABASE — SCHEMA COMPLETO
--  Patrones: Materialized View · Temporal Tables · Optimistic
--  Locking · Soft Delete · OLTP · LOPD/Hash · InnoDB · UTF8MB4
-- ============================================================

SET NAMES utf8mb4;
SET character_set_client  = utf8mb4;
SET character_set_results = utf8mb4;
SET collation_connection  = utf8mb4_unicode_ci;

CREATE DATABASE IF NOT EXISTS ecommerce
  CHARACTER SET  utf8mb4        -- soporta emojis (4 bytes)
  COLLATE        utf8mb4_unicode_ci;

USE ecommerce;

-- ============================================================
-- BLOQUE 0 · AUDITORÍA GLOBAL
-- Tabla base: todos los cambios quedan registrados aquí.
-- ============================================================

-- Vamos a realizar, los procedures que va a haber entre las transacciones que vaya a haber to tables. para como consultar sobre las demas consultas.

CREATE TABLE auditoria (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  tabla           VARCHAR(64)   NOT NULL,
  fila_id         BIGINT UNSIGNED NOT NULL,
  accion          ENUM('INSERT','UPDATE','DELETE') NOT NULL,
  campo           VARCHAR(64),
  valor_anterior  TEXT CHARACTER SET utf8mb4,
  valor_nuevo     TEXT CHARACTER SET utf8mb4,
  usuario_id      BIGINT UNSIGNED,
  ip              VARCHAR(45),
  fecha           DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_tabla_fila (tabla, fila_id),
  INDEX idx_fecha      (fecha)
) ENGINE=InnoDB
  CHARACTER SET utf8mb4
  COLLATE utf8mb4_unicode_ci;


-- ============================================================
-- BLOQUE 1 · JERARQUÍA DE PRODUCTOS
--  [productos] → [ropa] → [alimentos_deportivos]
--  + Temporal Table Pattern (valid_from / valid_to)
--  + Optimistic Locking (version)
--  + Soft Delete (deleted_at)
-- ============================================================

CREATE TABLE productos (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  sku             VARCHAR(64)    NOT NULL UNIQUE,
  nombre          VARCHAR(255)   NOT NULL,
  descripcion     TEXT,
  precio          DECIMAL(12,2)  NOT NULL,
  categoria       ENUM('ropa','alimento_deportivo','otro') NOT NULL,
  -- Soft Delete
  deleted_at      DATETIME       DEFAULT NULL,
  -- Temporal Table Pattern
  valid_from      DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  valid_to        DATETIME(6)    NOT NULL DEFAULT '9999-12-31 23:59:59.999999',
  -- Optimistic Locking
  version         INT UNSIGNED   NOT NULL DEFAULT 0,
  -- Timestamps
  creado_en       DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  actualizado_en  DATETIME(6)    NOT NULL DEFAULT CURRENT_TIMESTAMP(6)
                                 ON UPDATE CURRENT_TIMESTAMP(6),
  INDEX idx_categoria  (categoria),
  INDEX idx_valid      (valid_from, valid_to),
  INDEX idx_deleted    (deleted_at)
) ENGINE=InnoDB
  CHARACTER SET utf8mb4
  COLLATE utf8mb4_unicode_ci;

-- Historial temporal de productos (versiones anteriores)
CREATE TABLE productos_historial (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  producto_id     BIGINT UNSIGNED NOT NULL,
  sku             VARCHAR(64),
  nombre          VARCHAR(255),
  precio          DECIMAL(12,2),
  valid_from      DATETIME(6),
  valid_to        DATETIME(6),
  version         INT UNSIGNED,
  archivado_en    DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_producto (producto_id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;


-- Subtabla: ROPA
CREATE TABLE ropa (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  producto_id     BIGINT UNSIGNED NOT NULL UNIQUE,
  talla           VARCHAR(10),
  color           VARCHAR(50),
  genero          ENUM('hombre','mujer','unisex','nino') DEFAULT 'unisex',
  material        VARCHAR(100),
  -- Temporal + OL
  valid_from      DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  valid_to        DATETIME(6) NOT NULL DEFAULT '9999-12-31 23:59:59.999999',
  version         INT UNSIGNED NOT NULL DEFAULT 0,
  deleted_at      DATETIME DEFAULT NULL,
  CONSTRAINT fk_ropa_producto
    FOREIGN KEY (producto_id) REFERENCES productos(id)
    ON DELETE CASCADE
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;


-- Subtabla: ALIMENTOS DEPORTIVOS
CREATE TABLE alimentos_deportivos (
  id                  BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  producto_id         BIGINT UNSIGNED NOT NULL UNIQUE,
  sabor               VARCHAR(50),
  peso_gramos         DECIMAL(8,2),
  calorias_por_100g   DECIMAL(6,2),
  proteinas_g         DECIMAL(6,2),
  carbohidratos_g     DECIMAL(6,2),
  grasas_g            DECIMAL(6,2),
  apto_vegano         TINYINT(1) DEFAULT 0,
  fecha_caducidad     DATE,
  -- Temporal + OL
  valid_from          DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  valid_to            DATETIME(6) NOT NULL DEFAULT '9999-12-31 23:59:59.999999',
  version             INT UNSIGNED NOT NULL DEFAULT 0,
  deleted_at          DATETIME DEFAULT NULL,
  CONSTRAINT fk_alim_producto
    FOREIGN KEY (producto_id) REFERENCES productos(id)
    ON DELETE CASCADE
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;


-- ============================================================
-- BLOQUE 2 · STOCK Y PROVEEDORES
-- ============================================================

CREATE TABLE proveedores (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  nombre          VARCHAR(255) NOT NULL,
  email           VARCHAR(255),         -- se puede hashear si LOPD lo requiere
  telefono        VARCHAR(30),
  pais            VARCHAR(80),
  activo          TINYINT(1) DEFAULT 1,
  deleted_at      DATETIME DEFAULT NULL,
  valid_from      DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  valid_to        DATETIME(6) NOT NULL DEFAULT '9999-12-31 23:59:59.999999',
  version         INT UNSIGNED NOT NULL DEFAULT 0,
  creado_en       DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;


CREATE TABLE stock (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  producto_id     BIGINT UNSIGNED NOT NULL,
  proveedor_id    BIGINT UNSIGNED NOT NULL,
  cantidad        INT UNSIGNED    NOT NULL DEFAULT 0,
  ubicacion       VARCHAR(100),          -- almacén / pasillo
  -- Optimistic Locking crítico para evitar race conditions
  version         INT UNSIGNED NOT NULL DEFAULT 0,
  actualizado_en  DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6)
                              ON UPDATE CURRENT_TIMESTAMP(6),
  UNIQUE KEY uq_producto_proveedor (producto_id, proveedor_id),
  CONSTRAINT fk_stock_producto
    FOREIGN KEY (producto_id)  REFERENCES productos(id),
  CONSTRAINT fk_stock_proveedor
    FOREIGN KEY (proveedor_id) REFERENCES proveedores(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- Ejemplo de UPDATE con Optimistic Locking en stock:
-- UPDATE stock
--   SET cantidad = cantidad - 1, version = version + 1
--   WHERE id = ? AND version = ?;   -- si afecta 0 filas → conflicto


-- ============================================================
-- BLOQUE 3 · CLIENTES (LOPD — datos hasheados / separados)
--  Separación máxima:
--    clientes          → datos de sesión (hash del email)
--    clientes_privado  → datos PII reales (cifrados/hasheados)
--    direcciones       → datos postales
-- ============================================================

-- Tabla pública: sin PII en claro
CREATE TABLE clientes (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  -- LOPD: guardamos HASH del email, no el email real
  email_hash      CHAR(64)  NOT NULL UNIQUE,  -- SHA-256 hex
  username        VARCHAR(80),
  -- Soft Delete + Temporal + OL
  deleted_at      DATETIME DEFAULT NULL,
  valid_from      DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  valid_to        DATETIME(6) NOT NULL DEFAULT '9999-12-31 23:59:59.999999',
  version         INT UNSIGNED NOT NULL DEFAULT 0,
  creado_en       DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_email_hash (email_hash)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- Tabla privada: PII cifrada (AES_ENCRYPT / vault externo)
CREATE TABLE clientes_privado (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  cliente_id      BIGINT UNSIGNED NOT NULL UNIQUE,
  -- Campos cifrados en capa aplicación o AES_ENCRYPT MySQL
  nombre_cifrado  VARBINARY(512),
  apellido_cifrado VARBINARY(512),
  telefono_cifrado VARBINARY(256),
  dni_hash        CHAR(64),              -- SHA-256 del DNI
  fecha_nac       DATE,
  consentimiento_rgpd TINYINT(1) DEFAULT 0,
  fecha_consentimiento DATETIME,
  version         INT UNSIGNED NOT NULL DEFAULT 0,
  CONSTRAINT fk_priv_cliente
    FOREIGN KEY (cliente_id) REFERENCES clientes(id) ON DELETE CASCADE
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;


-- Direcciones (separadas de clientes según LOPD)
CREATE TABLE direcciones (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  cliente_id      BIGINT UNSIGNED NOT NULL,
  alias           VARCHAR(50) DEFAULT 'Casa',
  linea1_cifrado  VARBINARY(512),        -- calle + número cifrado
  linea2          VARCHAR(100),
  ciudad          VARCHAR(100),
  provincia       VARCHAR(100),
  codigo_postal   VARCHAR(10),
  pais            VARCHAR(80) DEFAULT 'ES',
  es_principal    TINYINT(1) DEFAULT 0,
  deleted_at      DATETIME DEFAULT NULL,
  version         INT UNSIGNED NOT NULL DEFAULT 0,
  CONSTRAINT fk_dir_cliente
    FOREIGN KEY (cliente_id) REFERENCES clientes(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;


-- ============================================================
-- BLOQUE 4 · MEDIOS DE PAGO, TIPOS Y CUOTAS
-- ============================================================

-- Tipos de pago disponibles (catálogo empresarial)
CREATE TABLE tipo_pagos (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  nombre          VARCHAR(80) NOT NULL UNIQUE,  -- 'tarjeta','bizum','transferencia','aplazame'
  descripcion     VARCHAR(255),
  activo          TINYINT(1) DEFAULT 1,
  admite_cuotas   TINYINT(1) DEFAULT 0,
  max_cuotas      TINYINT UNSIGNED DEFAULT 1
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- Medios de pago guardados por cliente (tokenizados — LOPD)
CREATE TABLE medios_pago (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  cliente_id      BIGINT UNSIGNED NOT NULL,
  tipo_pago_id    BIGINT UNSIGNED NOT NULL,
  -- Token del PSP (Stripe, Redsys…) — NUNCA datos de tarjeta en claro
  token_psp       VARCHAR(255) NOT NULL,
  ultimos4        CHAR(4),
  caducidad_mes   TINYINT UNSIGNED,
  caducidad_anyo  SMALLINT UNSIGNED,
  es_principal    TINYINT(1) DEFAULT 0,
  deleted_at      DATETIME DEFAULT NULL,
  version         INT UNSIGNED NOT NULL DEFAULT 0,
  creado_en       DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  CONSTRAINT fk_mp_cliente
    FOREIGN KEY (cliente_id)   REFERENCES clientes(id),
  CONSTRAINT fk_mp_tipo
    FOREIGN KEY (tipo_pago_id) REFERENCES tipo_pagos(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;


-- ============================================================
-- BLOQUE 5 · PEDIDOS Y DETALLE
-- ============================================================

CREATE TABLE pedidos (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  cliente_id      BIGINT UNSIGNED NOT NULL,
  direccion_id    BIGINT UNSIGNED NOT NULL,
  estado          ENUM('pendiente','confirmado','enviado',
                       'entregado','cancelado','devuelto')
                  NOT NULL DEFAULT 'pendiente',
  total           DECIMAL(12,2) NOT NULL DEFAULT 0.00,
  moneda          CHAR(3)       NOT NULL DEFAULT 'EUR',
  notas           TEXT,
  -- Soft Delete + Temporal + OL
  deleted_at      DATETIME DEFAULT NULL,
  valid_from      DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  valid_to        DATETIME(6) NOT NULL DEFAULT '9999-12-31 23:59:59.999999',
  version         INT UNSIGNED NOT NULL DEFAULT 0,
  creado_en       DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  actualizado_en  DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6)
                              ON UPDATE CURRENT_TIMESTAMP(6),
  INDEX idx_cliente  (cliente_id),
  INDEX idx_estado   (estado),
  CONSTRAINT fk_pedido_cliente
    FOREIGN KEY (cliente_id)   REFERENCES clientes(id),
  CONSTRAINT fk_pedido_dir
    FOREIGN KEY (direccion_id) REFERENCES direcciones(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;


CREATE TABLE detalle_pedido (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  pedido_id       BIGINT UNSIGNED NOT NULL,
  producto_id     BIGINT UNSIGNED NOT NULL,
  cantidad        SMALLINT UNSIGNED NOT NULL DEFAULT 1,
  precio_unitario DECIMAL(12,2)   NOT NULL,   -- precio en el momento de compra
  descuento       DECIMAL(5,2)    DEFAULT 0,
  subtotal        DECIMAL(12,2)
                  GENERATED ALWAYS AS
                    (cantidad * precio_unitario * (1 - descuento/100))
                  STORED,
  version         INT UNSIGNED NOT NULL DEFAULT 0,
  CONSTRAINT fk_dp_pedido
    FOREIGN KEY (pedido_id)   REFERENCES pedidos(id)  ON DELETE CASCADE,
  CONSTRAINT fk_dp_producto
    FOREIGN KEY (producto_id) REFERENCES productos(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;


-- ============================================================
-- BLOQUE 6 · PAGOS (con cuotas / aplazado)
-- ============================================================

CREATE TABLE pagos (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  pedido_id       BIGINT UNSIGNED NOT NULL,
  medio_pago_id   BIGINT UNSIGNED NOT NULL,
  tipo_pago_id    BIGINT UNSIGNED NOT NULL,
  importe_total   DECIMAL(12,2) NOT NULL,
  moneda          CHAR(3) NOT NULL DEFAULT 'EUR',
  estado          ENUM('iniciado','autorizado','capturado',
                       'rechazado','reembolsado') NOT NULL DEFAULT 'iniciado',
  referencia_psp  VARCHAR(255),          -- ID transacción del PSP
  -- Temporal + OL
  valid_from      DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  valid_to        DATETIME(6) NOT NULL DEFAULT '9999-12-31 23:59:59.999999',
  version         INT UNSIGNED NOT NULL DEFAULT 0,
  creado_en       DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  CONSTRAINT fk_pago_pedido
    FOREIGN KEY (pedido_id)    REFERENCES pedidos(id),
  CONSTRAINT fk_pago_medio
    FOREIGN KEY (medio_pago_id) REFERENCES medios_pago(id),
  CONSTRAINT fk_pago_tipo
    FOREIGN KEY (tipo_pago_id)  REFERENCES tipo_pagos(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;


-- Cuotas de un pago aplazado
CREATE TABLE pago_cuotas (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  pago_id         BIGINT UNSIGNED NOT NULL,
  numero_cuota    TINYINT UNSIGNED NOT NULL,
  importe         DECIMAL(12,2)   NOT NULL,
  fecha_vencimiento DATE           NOT NULL,
  fecha_cobro     DATETIME        DEFAULT NULL,
  estado          ENUM('pendiente','cobrada','vencida','cancelada')
                  NOT NULL DEFAULT 'pendiente',
  version         INT UNSIGNED NOT NULL DEFAULT 0,
  UNIQUE KEY uq_pago_cuota (pago_id, numero_cuota),
  CONSTRAINT fk_cuota_pago
    FOREIGN KEY (pago_id) REFERENCES pagos(id) ON DELETE CASCADE
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;


-- ============================================================
-- BLOQUE 7 · MATERIALIZED VIEW PATTERN
--  Persistencia de resultado de consulta costosa:
--  resumen de ventas por producto (se recalcula periódicamente)
-- ============================================================

CREATE TABLE mv_ventas_producto (
  producto_id       BIGINT UNSIGNED PRIMARY KEY,
  nombre            VARCHAR(255),
  categoria         VARCHAR(50),
  total_unidades    INT UNSIGNED    DEFAULT 0,
  total_ingresos    DECIMAL(14,2)   DEFAULT 0.00,
  num_pedidos       INT UNSIGNED    DEFAULT 0,
  ultimo_pedido_en  DATETIME,
  -- Control de refresco
  calculado_en      DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_categoria    (categoria),
  INDEX idx_ingresos     (total_ingresos),
  INDEX idx_calculado    (calculado_en)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci
  COMMENT='Materialized View: se recalcula con evento/job periódico';

-- Procedimiento para refrescar la Materialized View
DELIMITER $$
CREATE PROCEDURE sp_refresh_mv_ventas_producto()
BEGIN
  REPLACE INTO mv_ventas_producto
    (producto_id, nombre, categoria,
     total_unidades, total_ingresos, num_pedidos,
     ultimo_pedido_en, calculado_en)
  SELECT
    p.id,
    p.nombre,
    p.categoria,
    COALESCE(SUM(dp.cantidad), 0)        AS total_unidades,
    COALESCE(SUM(dp.subtotal), 0.00)     AS total_ingresos,
    COUNT(DISTINCT pe.id)                AS num_pedidos,
    MAX(pe.creado_en)                    AS ultimo_pedido_en,
    NOW(6)
  FROM productos   p
  LEFT JOIN detalle_pedido dp ON dp.producto_id = p.id
  LEFT JOIN pedidos         pe ON pe.id = dp.pedido_id
                               AND pe.deleted_at IS NULL
                               AND pe.estado NOT IN ('cancelado','devuelto')
  WHERE p.deleted_at IS NULL
  GROUP BY p.id, p.nombre, p.categoria;
END$$
DELIMITER ;

-- Event scheduler: refresco automático cada hora
CREATE EVENT IF NOT EXISTS ev_refresh_mv_ventas
  ON SCHEDULE EVERY 1 HOUR
  DO CALL sp_refresh_mv_ventas_producto();


-- ============================================================
-- BLOQUE 8 · TRIGGERS DE AUDITORÍA (ejemplos clave)
-- ============================================================

DELIMITER $$

-- Auditar UPDATE de productos (columna precio)
CREATE TRIGGER trg_productos_after_update
AFTER UPDATE ON productos
FOR EACH ROW
BEGIN
  IF OLD.precio <> NEW.precio THEN
    INSERT INTO auditoria
      (tabla, fila_id, accion, campo, valor_anterior, valor_nuevo)
    VALUES
      ('productos', NEW.id, 'UPDATE', 'precio',
       CAST(OLD.precio AS CHAR), CAST(NEW.precio AS CHAR));
  END IF;
  IF OLD.deleted_at IS NULL AND NEW.deleted_at IS NOT NULL THEN
    INSERT INTO auditoria
      (tabla, fila_id, accion, campo, valor_anterior, valor_nuevo)
    VALUES
      ('productos', NEW.id, 'DELETE', 'deleted_at', NULL,
       CAST(NEW.deleted_at AS CHAR));
  END IF;
END$$

-- Auditar cambios de estado en pedidos
CREATE TRIGGER trg_pedidos_after_update
AFTER UPDATE ON pedidos
FOR EACH ROW
BEGIN
  IF OLD.estado <> NEW.estado THEN
    INSERT INTO auditoria
      (tabla, fila_id, accion, campo, valor_anterior, valor_nuevo)
    VALUES
      ('pedidos', NEW.id, 'UPDATE', 'estado', OLD.estado, NEW.estado);
  END IF;
END$$

-- Auditar cobro de cuotas
CREATE TRIGGER trg_cuotas_after_update
AFTER UPDATE ON pago_cuotas
FOR EACH ROW
BEGIN
  IF OLD.estado <> NEW.estado THEN
    INSERT INTO auditoria
      (tabla, fila_id, accion, campo, valor_anterior, valor_nuevo)
    VALUES
      ('pago_cuotas', NEW.id, 'UPDATE', 'estado', OLD.estado, NEW.estado);
  END IF;
END$$

DELIMITER ;


-- ============================================================
-- BLOQUE 9 · DATOS SEMILLA (tipo_pagos)
-- ============================================================

INSERT INTO tipo_pagos (nombre, descripcion, activo, admite_cuotas, max_cuotas)
VALUES
  ('tarjeta_credito',  'Visa / Mastercard / Amex',          1, 1, 36),
  ('tarjeta_debito',   'Visa Débito / Maestro',             1, 0,  1),
  ('bizum',            'Pago inmediato móvil',              1, 0,  1),
  ('transferencia',    'Transferencia bancaria SEPA',       1, 0,  1),
  ('paypal',           'PayPal (con/sin financiación)',     1, 1, 12),
  ('aplazame',         'Aplazame — financiación al consumo',1, 1, 36),
  ('cofidis',          'Cofidis Pay',                       1, 1, 48),
  ('contra_reembolso', 'Pago en entrega',                  1, 0,  1);


-- ============================================================
-- FIN DEL SCHEMA
-- ============================================================
-- ============================================================
--  E-COMMERCE · MÓDULO DE SEGURIDAD, PAGOS Y REEMBOLSOS
--  Añade sobre el schema base:
--    · Security Process (usuarios DB con mínimos privilegios)
--    · Tabla pago_estados_log (inmutable — solo INSERT)
--    · Tabla reembolsos + reembolso_items
--    · SP: sp_completar_pago   (TRANSACTION + validación estricta)
--    · SP: sp_solicitar_reembolso
--    · SP: sp_procesar_reembolso
--    · SP: sp_soft_delete_seguro  (borrado controlado único punto)
--    · Triggers: bloqueo directo de UPDATE/DELETE en pagos
-- ============================================================

USE ecommerce;

-- ============================================================
-- BLOQUE A · SECURITY PROCESS — USUARIOS Y PRIVILEGIOS
--  Principio: mínimo privilegio, un usuario por rol,
--  ningún usuario de app tiene DROP / TRUNCATE / DELETE directo
--  sobre tablas de pagos.
-- ============================================================

-- Usuario de solo lectura (reporting, BI)
CREATE USER IF NOT EXISTS 'ec_reader'@'%'
  IDENTIFIED WITH caching_sha2_password BY 'CHANGE_ME_reader_2024!';
GRANT SELECT ON ecommerce.* TO 'ec_reader'@'%';

-- Usuario de aplicación web (nunca toca pagos directamente)
CREATE USER IF NOT EXISTS 'ec_app'@'%'
  IDENTIFIED WITH caching_sha2_password BY 'CHANGE_ME_app_2024!';
GRANT SELECT, INSERT, UPDATE ON ecommerce.clientes         TO 'ec_app'@'%';
GRANT SELECT, INSERT, UPDATE ON ecommerce.clientes_privado TO 'ec_app'@'%';
GRANT SELECT, INSERT, UPDATE ON ecommerce.direcciones      TO 'ec_app'@'%';
GRANT SELECT, INSERT, UPDATE ON ecommerce.pedidos          TO 'ec_app'@'%';
GRANT SELECT, INSERT         ON ecommerce.detalle_pedido   TO 'ec_app'@'%';
GRANT SELECT                 ON ecommerce.pagos            TO 'ec_app'@'%';
GRANT SELECT                 ON ecommerce.pago_estados_log TO 'ec_app'@'%';
GRANT SELECT                 ON ecommerce.medios_pago      TO 'ec_app'@'%';
GRANT SELECT                 ON ecommerce.tipo_pagos       TO 'ec_app'@'%';
GRANT SELECT                 ON ecommerce.productos        TO 'ec_app'@'%';
GRANT SELECT                 ON ecommerce.stock            TO 'ec_app'@'%';
-- Solo puede llamar procedures, no escribir pagos directamente
GRANT EXECUTE ON PROCEDURE ecommerce.sp_completar_pago      TO 'ec_app'@'%';
GRANT EXECUTE ON PROCEDURE ecommerce.sp_solicitar_reembolso  TO 'ec_app'@'%';
GRANT EXECUTE ON PROCEDURE ecommerce.sp_soft_delete_seguro   TO 'ec_app'@'%';

-- Usuario de pagos/PSP (solo procedures de pago)
CREATE USER IF NOT EXISTS 'ec_pago'@'%'
  IDENTIFIED WITH caching_sha2_password BY 'CHANGE_ME_pago_2024!';
GRANT EXECUTE ON PROCEDURE ecommerce.sp_completar_pago     TO 'ec_pago'@'%';
GRANT EXECUTE ON PROCEDURE ecommerce.sp_procesar_reembolso TO 'ec_pago'@'%';
GRANT SELECT  ON ecommerce.pagos                           TO 'ec_pago'@'%';
GRANT SELECT  ON ecommerce.pago_estados_log                TO 'ec_pago'@'%';

-- Usuario de administración controlada (NO puede borrar pagos)
CREATE USER IF NOT EXISTS 'ec_admin'@'localhost'
  IDENTIFIED WITH caching_sha2_password BY 'CHANGE_ME_admin_2024!';
GRANT SELECT, INSERT, UPDATE ON ecommerce.* TO 'ec_admin'@'localhost';
GRANT EXECUTE ON ecommerce.* TO 'ec_admin'@'localhost';
-- Expresamente SIN DELETE ni DROP en tablas financieras

FLUSH PRIVILEGES;


-- ============================================================
-- BLOQUE B · LOG INMUTABLE DE ESTADOS DE PAGO
--  Esta tabla NO tiene UPDATE ni DELETE permitido.
--  Solo crece. Es el registro de verdad del ciclo de vida
--  de cada pago. Ni el admin puede borrar filas.
-- ============================================================

CREATE TABLE IF NOT EXISTS pago_estados_log (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  pago_id         BIGINT UNSIGNED NOT NULL,
  estado_anterior ENUM('iniciado','autorizado','capturado',
                       'rechazado','reembolsado','reembolso_parcial')
                  DEFAULT NULL,
  estado_nuevo    ENUM('iniciado','autorizado','capturado',
                       'rechazado','reembolsado','reembolso_parcial')
                  NOT NULL,
  importe_afectado DECIMAL(12,2) DEFAULT NULL,
  referencia_psp  VARCHAR(255),
  motivo          VARCHAR(500),
  -- Quién y desde dónde
  usuario_db      VARCHAR(80) NOT NULL DEFAULT (CURRENT_USER()),
  ip_origen       VARCHAR(45),
  -- Inmutable: no se puede cambiar ni borrar
  registrado_en   DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_pago   (pago_id),
  INDEX idx_estado (estado_nuevo),
  INDEX idx_fecha  (registrado_en),
  CONSTRAINT fk_log_pago
    FOREIGN KEY (pago_id) REFERENCES pagos(id)
) ENGINE=InnoDB
  CHARACTER SET utf8mb4
  COLLATE utf8mb4_unicode_ci
  COMMENT='Append-only: nunca se modifica ni borra. Única fuente de verdad del estado de un pago.';


-- ============================================================
-- BLOQUE C · REEMBOLSOS
-- ============================================================

CREATE TABLE IF NOT EXISTS reembolsos (
  id                  BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  pago_id             BIGINT UNSIGNED NOT NULL,
  pedido_id           BIGINT UNSIGNED NOT NULL,
  motivo              ENUM(
    'devolucion_producto','error_cobro','duplicado',
    'fraude','insatisfaccion','otro'
  ) NOT NULL,
  descripcion         VARCHAR(500),
  importe_solicitado  DECIMAL(12,2) NOT NULL,
  importe_aprobado    DECIMAL(12,2) DEFAULT NULL,
  estado              ENUM(
    'solicitado','en_revision','aprobado',
    'rechazado','procesado','fallido'
  ) NOT NULL DEFAULT 'solicitado',
  referencia_psp_ref  VARCHAR(255)  DEFAULT NULL,  -- ID reembolso en PSP
  -- Quién solicitó y quién aprobó
  solicitado_por      BIGINT UNSIGNED NOT NULL,     -- cliente_id
  aprobado_por        BIGINT UNSIGNED DEFAULT NULL, -- admin_id
  -- Temporal + OL
  valid_from          DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  valid_to            DATETIME(6) NOT NULL DEFAULT '9999-12-31 23:59:59.999999',
  version             INT UNSIGNED NOT NULL DEFAULT 0,
  deleted_at          DATETIME DEFAULT NULL,
  creado_en           DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  actualizado_en      DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6)
                                  ON UPDATE CURRENT_TIMESTAMP(6),
  INDEX idx_pago      (pago_id),
  INDEX idx_estado    (estado),
  CONSTRAINT fk_ref_pago
    FOREIGN KEY (pago_id)   REFERENCES pagos(id),
  CONSTRAINT fk_ref_pedido
    FOREIGN KEY (pedido_id) REFERENCES pedidos(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;


-- Items concretos del reembolso (qué productos se devuelven)
CREATE TABLE IF NOT EXISTS reembolso_items (
  id                  BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  reembolso_id        BIGINT UNSIGNED NOT NULL,
  detalle_pedido_id   BIGINT UNSIGNED NOT NULL,
  cantidad_devuelta   SMALLINT UNSIGNED NOT NULL DEFAULT 1,
  importe_linea       DECIMAL(12,2) NOT NULL,
  motivo_linea        VARCHAR(255),
  CONSTRAINT fk_ri_reembolso
    FOREIGN KEY (reembolso_id)      REFERENCES reembolsos(id) ON DELETE CASCADE,
  CONSTRAINT fk_ri_detalle
    FOREIGN KEY (detalle_pedido_id) REFERENCES detalle_pedido(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;


-- ============================================================
-- BLOQUE D · TRIGGERS DE BLINDAJE EN PAGOS
--  Nadie puede hacer UPDATE directo de estado en pagos.
--  Nadie puede hacer DELETE en pagos ni en pago_estados_log.
-- ============================================================

DELIMITER $$

-- Bloquear UPDATE directo de estado en pagos
-- (solo el procedure sp_completar_pago puede hacerlo)
CREATE TRIGGER trg_pagos_before_update
BEFORE UPDATE ON pagos
FOR EACH ROW
BEGIN
  -- Permitir solo si viene del procedure interno
  -- (se controla via variable de sesión que el procedure activa)
  IF @_pago_procedure_activo IS NULL OR @_pago_procedure_activo != 1 THEN
    SIGNAL SQLSTATE '45000'
      SET MESSAGE_TEXT = 'SEGURIDAD: UPDATE directo en pagos no permitido. Use sp_completar_pago.';
  END IF;
END$$

-- Bloquear DELETE directo en pagos (absolutamente prohibido)
CREATE TRIGGER trg_pagos_before_delete
BEFORE DELETE ON pagos
FOR EACH ROW
BEGIN
  SIGNAL SQLSTATE '45000'
    SET MESSAGE_TEXT = 'SEGURIDAD: DELETE en pagos esta prohibido. Los pagos son inmutables.';
END$$

-- Bloquear UPDATE y DELETE en pago_estados_log (append-only)
CREATE TRIGGER trg_log_before_update
BEFORE UPDATE ON pago_estados_log
FOR EACH ROW
BEGIN
  SIGNAL SQLSTATE '45000'
    SET MESSAGE_TEXT = 'SEGURIDAD: pago_estados_log es inmutable. No se permite UPDATE.';
END$$

CREATE TRIGGER trg_log_before_delete
BEFORE DELETE ON pago_estados_log
FOR EACH ROW
BEGIN
  SIGNAL SQLSTATE '45000'
    SET MESSAGE_TEXT = 'SEGURIDAD: pago_estados_log es inmutable. No se permite DELETE.';
END$$

-- Auditar reembolsos
CREATE TRIGGER trg_reembolsos_after_update
AFTER UPDATE ON reembolsos
FOR EACH ROW
BEGIN
  IF OLD.estado <> NEW.estado THEN
    INSERT INTO auditoria
      (tabla, fila_id, accion, campo, valor_anterior, valor_nuevo, usuario_db)
    VALUES
      ('reembolsos', NEW.id, 'UPDATE', 'estado',
       OLD.estado, NEW.estado, CURRENT_USER());
  END IF;
END$$

DELIMITER ;


-- ============================================================
-- BLOQUE E · SP: sp_completar_pago
--  Único punto de entrada para registrar un pago completado.
--  · TRANSACTION con ROLLBACK en cualquier error
--  · Valida que el pago exista, pertenezca al pedido y esté
--    en estado válido para la transición solicitada
--  · Solo guarda estado en pago_estados_log (no datos de tarjeta)
--  · Actualiza pedido y stock de forma atómica
-- ============================================================

DELIMITER $$

CREATE PROCEDURE sp_completar_pago(
  IN  p_pago_id         BIGINT UNSIGNED,
  IN  p_pedido_id       BIGINT UNSIGNED,
  IN  p_estado_nuevo    VARCHAR(30),     -- 'autorizado' | 'capturado' | 'rechazado'
  IN  p_referencia_psp  VARCHAR(255),    -- token/ID del PSP — NUNCA datos de tarjeta
  IN  p_ip_origen       VARCHAR(45),
  OUT p_resultado       VARCHAR(200)
)
BEGIN
  -- Variables locales
  DECLARE v_estado_actual   VARCHAR(30);
  DECLARE v_version         INT UNSIGNED;
  DECLARE v_importe         DECIMAL(12,2);
  DECLARE v_pedido_estado   VARCHAR(30);
  DECLARE v_rows_afectadas  INT;
  DECLARE v_log_id          BIGINT UNSIGNED;

  -- Handler genérico: rollback ante cualquier error SQL
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    SET @_pago_procedure_activo = NULL;
    ROLLBACK;
    SET p_resultado = 'ERROR: transaccion revertida por excepcion SQL.';
  END;

  -- ── Validaciones previas (fuera de transacción) ──────────

  -- 1. Verificar que el estado solicitado es válido
  IF p_estado_nuevo NOT IN ('autorizado','capturado','rechazado') THEN
    SET p_resultado = 'ERROR: estado_nuevo no valido.';
    LEAVE sp_completar_pago;
  END IF;

  -- 2. Leer estado actual del pago
  SELECT estado, version, importe_total
  INTO   v_estado_actual, v_version, v_importe
  FROM   pagos
  WHERE  id = p_pago_id AND pedido_id = p_pedido_id
  LIMIT  1;

  IF v_estado_actual IS NULL THEN
    SET p_resultado = 'ERROR: pago no encontrado o no pertenece al pedido.';
    LEAVE sp_completar_pago;
  END IF;

  -- 3. Validar transición de estado (máquina de estados)
  IF NOT (
       (v_estado_actual = 'iniciado'   AND p_estado_nuevo IN ('autorizado','rechazado'))
    OR (v_estado_actual = 'autorizado' AND p_estado_nuevo = 'capturado')
  ) THEN
    SET p_resultado = CONCAT('ERROR: transicion no permitida de ', v_estado_actual,
                             ' a ', p_estado_nuevo);
    LEAVE sp_completar_pago;
  END IF;

  -- ── TRANSACCIÓN ATÓMICA ───────────────────────────────────
  SET @_pago_procedure_activo = 1;
  START TRANSACTION;

    -- 4. Actualizar estado del pago con Optimistic Locking
    UPDATE pagos
    SET
      estado        = p_estado_nuevo,
      referencia_psp = p_referencia_psp,
      version       = version + 1,
      valid_from    = NOW(6)
    WHERE id        = p_pago_id
      AND version   = v_version;       -- Optimistic Locking

    SET v_rows_afectadas = ROW_COUNT();

    IF v_rows_afectadas = 0 THEN
      ROLLBACK;
      SET @_pago_procedure_activo = NULL;
      SET p_resultado = 'ERROR: conflicto de version (Optimistic Locking). Reintente.';
      LEAVE sp_completar_pago;
    END IF;

    -- 5. Insertar en log inmutable (única fuente de verdad)
    INSERT INTO pago_estados_log
      (pago_id, estado_anterior, estado_nuevo,
       importe_afectado, referencia_psp, motivo,
       usuario_db, ip_origen)
    VALUES
      (p_pago_id, v_estado_actual, p_estado_nuevo,
       v_importe, p_referencia_psp, 'Completado via sp_completar_pago',
       CURRENT_USER(), p_ip_origen);

    -- 6. Si el pago se captura → confirmar pedido y descontar stock
    IF p_estado_nuevo = 'capturado' THEN

      UPDATE pedidos
      SET estado   = 'confirmado',
          version  = version + 1
      WHERE id     = p_pedido_id
        AND estado = 'pendiente';

      -- Descontar stock con Optimistic Locking por producto
      UPDATE stock s
        INNER JOIN detalle_pedido dp ON dp.producto_id = s.producto_id
      SET
        s.cantidad = s.cantidad - dp.cantidad,
        s.version  = s.version + 1
      WHERE dp.pedido_id = p_pedido_id
        AND s.cantidad   >= dp.cantidad;  -- evitar stock negativo

      -- Si algún producto no tenía suficiente stock → revertir
      -- (verificamos que los rows actualizados = líneas del pedido)
      IF ROW_COUNT() < (SELECT COUNT(*) FROM detalle_pedido WHERE pedido_id = p_pedido_id) THEN
        ROLLBACK;
        SET @_pago_procedure_activo = NULL;
        SET p_resultado = 'ERROR: stock insuficiente para uno o mas productos.';
        LEAVE sp_completar_pago;
      END IF;

    END IF;

    -- 7. Si el pago se rechaza → pedido vuelve a cancelado
    IF p_estado_nuevo = 'rechazado' THEN
      UPDATE pedidos
      SET estado  = 'cancelado',
          version = version + 1
      WHERE id    = p_pedido_id;
    END IF;

    -- 8. Auditoría
    INSERT INTO auditoria
      (tabla, fila_id, accion, campo, valor_anterior, valor_nuevo, ip)
    VALUES
      ('pagos', p_pago_id, 'UPDATE', 'estado',
       v_estado_actual, p_estado_nuevo, p_ip_origen);

  COMMIT;
  SET @_pago_procedure_activo = NULL;
  SET p_resultado = CONCAT('OK: pago ', p_pago_id, ' -> ', p_estado_nuevo);

END$$
DELIMITER ;


-- ============================================================
-- BLOQUE F · SP: sp_solicitar_reembolso
--  El cliente solicita un reembolso. No mueve dinero.
--  Solo crea el registro y valida que el pago esté capturado.
-- ============================================================

DELIMITER $$

CREATE PROCEDURE sp_solicitar_reembolso(
  IN  p_pago_id            BIGINT UNSIGNED,
  IN  p_pedido_id          BIGINT UNSIGNED,
  IN  p_cliente_id         BIGINT UNSIGNED,
  IN  p_motivo             VARCHAR(50),
  IN  p_descripcion        VARCHAR(500),
  IN  p_importe_solicitado DECIMAL(12,2),
  OUT p_reembolso_id       BIGINT UNSIGNED,
  OUT p_resultado          VARCHAR(200)
)
BEGIN
  DECLARE v_estado_pago     VARCHAR(30);
  DECLARE v_importe_total   DECIMAL(12,2);
  DECLARE v_ya_reembolsado  DECIMAL(12,2);

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    SET p_resultado = 'ERROR: excepcion al crear solicitud de reembolso.';
  END;

  -- Validar que el pago existe y está capturado
  SELECT estado, importe_total
  INTO   v_estado_pago, v_importe_total
  FROM   pagos
  WHERE  id = p_pago_id AND pedido_id = p_pedido_id
  LIMIT  1;

  IF v_estado_pago IS NULL THEN
    SET p_resultado = 'ERROR: pago no encontrado.';
    LEAVE sp_solicitar_reembolso;
  END IF;

  IF v_estado_pago NOT IN ('capturado','reembolso_parcial') THEN
    SET p_resultado = CONCAT('ERROR: no se puede reembolsar un pago en estado ', v_estado_pago);
    LEAVE sp_solicitar_reembolso;
  END IF;

  -- Validar que no supere el importe disponible
  SELECT COALESCE(SUM(importe_aprobado), 0)
  INTO   v_ya_reembolsado
  FROM   reembolsos
  WHERE  pago_id = p_pago_id
    AND  estado IN ('aprobado','procesado');

  IF (v_ya_reembolsado + p_importe_solicitado) > v_importe_total THEN
    SET p_resultado = CONCAT('ERROR: importe supera lo disponible. Disponible: ',
                             (v_importe_total - v_ya_reembolsado));
    LEAVE sp_solicitar_reembolso;
  END IF;

  START TRANSACTION;

    INSERT INTO reembolsos
      (pago_id, pedido_id, motivo, descripcion,
       importe_solicitado, estado, solicitado_por)
    VALUES
      (p_pago_id, p_pedido_id, p_motivo, p_descripcion,
       p_importe_solicitado, 'solicitado', p_cliente_id);

    SET p_reembolso_id = LAST_INSERT_ID();

    INSERT INTO auditoria
      (tabla, fila_id, accion, campo, valor_anterior, valor_nuevo)
    VALUES
      ('reembolsos', p_reembolso_id, 'INSERT', 'estado',
       NULL, 'solicitado');

  COMMIT;
  SET p_resultado = CONCAT('OK: reembolso ', p_reembolso_id, ' creado en estado solicitado.');

END$$
DELIMITER ;


-- ============================================================
-- BLOQUE G · SP: sp_procesar_reembolso
--  Procesado por sistema/admin tras aprobación del PSP.
--  Actualiza estado del pago y registra en log inmutable.
-- ============================================================

DELIMITER $$

CREATE PROCEDURE sp_procesar_reembolso(
  IN  p_reembolso_id      BIGINT UNSIGNED,
  IN  p_importe_aprobado  DECIMAL(12,2),
  IN  p_referencia_psp    VARCHAR(255),
  IN  p_admin_id          BIGINT UNSIGNED,
  IN  p_ip_origen         VARCHAR(45),
  OUT p_resultado         VARCHAR(200)
)
BEGIN
  DECLARE v_pago_id         BIGINT UNSIGNED;
  DECLARE v_pedido_id       BIGINT UNSIGNED;
  DECLARE v_estado_ref      VARCHAR(30);
  DECLARE v_version_ref     INT UNSIGNED;
  DECLARE v_version_pago    INT UNSIGNED;
  DECLARE v_importe_total   DECIMAL(12,2);
  DECLARE v_ya_reembolsado  DECIMAL(12,2);
  DECLARE v_estado_pago_nuevo VARCHAR(30);

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    SET @_pago_procedure_activo = NULL;
    ROLLBACK;
    SET p_resultado = 'ERROR: excepcion al procesar reembolso.';
  END;

  -- Leer reembolso
  SELECT pago_id, pedido_id, estado, version
  INTO   v_pago_id, v_pedido_id, v_estado_ref, v_version_ref
  FROM   reembolsos
  WHERE  id = p_reembolso_id AND deleted_at IS NULL
  LIMIT  1;

  IF v_pago_id IS NULL THEN
    SET p_resultado = 'ERROR: reembolso no encontrado.';
    LEAVE sp_procesar_reembolso;
  END IF;

  IF v_estado_ref NOT IN ('solicitado','en_revision','aprobado') THEN
    SET p_resultado = CONCAT('ERROR: reembolso no procesable en estado ', v_estado_ref);
    LEAVE sp_procesar_reembolso;
  END IF;

  -- Calcular nuevo estado del pago
  SELECT importe_total, version
  INTO   v_importe_total, v_version_pago
  FROM   pagos WHERE id = v_pago_id;

  SELECT COALESCE(SUM(importe_aprobado), 0)
  INTO   v_ya_reembolsado
  FROM   reembolsos
  WHERE  pago_id = v_pago_id AND estado = 'procesado';

  IF (v_ya_reembolsado + p_importe_aprobado) >= v_importe_total THEN
    SET v_estado_pago_nuevo = 'reembolsado';
  ELSE
    SET v_estado_pago_nuevo = 'reembolso_parcial';
  END IF;

  SET @_pago_procedure_activo = 1;
  START TRANSACTION;

    -- Actualizar reembolso con Optimistic Locking
    UPDATE reembolsos
    SET
      estado             = 'procesado',
      importe_aprobado   = p_importe_aprobado,
      referencia_psp_ref = p_referencia_psp,
      aprobado_por       = p_admin_id,
      version            = version + 1
    WHERE id      = p_reembolso_id
      AND version = v_version_ref;

    IF ROW_COUNT() = 0 THEN
      ROLLBACK;
      SET @_pago_procedure_activo = NULL;
      SET p_resultado = 'ERROR: conflicto de version en reembolso. Reintente.';
      LEAVE sp_procesar_reembolso;
    END IF;

    -- Actualizar estado del pago
    UPDATE pagos
    SET
      estado    = v_estado_pago_nuevo,
      version   = version + 1,
      valid_from = NOW(6)
    WHERE id      = v_pago_id
      AND version = v_version_pago;

    IF ROW_COUNT() = 0 THEN
      ROLLBACK;
      SET @_pago_procedure_activo = NULL;
      SET p_resultado = 'ERROR: conflicto de version en pago. Reintente.';
      LEAVE sp_procesar_reembolso;
    END IF;

    -- Log inmutable del cambio de estado
    INSERT INTO pago_estados_log
      (pago_id, estado_anterior, estado_nuevo,
       importe_afectado, referencia_psp, motivo,
       usuario_db, ip_origen)
    VALUES
      (v_pago_id, 'capturado', v_estado_pago_nuevo,
       p_importe_aprobado, p_referencia_psp,
       CONCAT('Reembolso ID:', p_reembolso_id),
       CURRENT_USER(), p_ip_origen);

    -- Actualizar pedido si reembolso total
    IF v_estado_pago_nuevo = 'reembolsado' THEN
      UPDATE pedidos
      SET estado  = 'devuelto',
          version = version + 1
      WHERE id = v_pedido_id;
    END IF;

    -- Auditoría
    INSERT INTO auditoria
      (tabla, fila_id, accion, campo, valor_anterior, valor_nuevo, ip)
    VALUES
      ('reembolsos', p_reembolso_id, 'UPDATE', 'estado',
       v_estado_ref, 'procesado', p_ip_origen),
      ('pagos', v_pago_id, 'UPDATE', 'estado',
       'capturado', v_estado_pago_nuevo, p_ip_origen);

  COMMIT;
  SET @_pago_procedure_activo = NULL;
  SET p_resultado = CONCAT('OK: reembolso procesado. Pago -> ', v_estado_pago_nuevo);

END$$
DELIMITER ;


-- ============================================================
-- BLOQUE H · SP: sp_soft_delete_seguro
--  Único punto de entrada para "borrar" cualquier entidad.
--  · Nunca hace DELETE físico
--  · Requiere motivo obligatorio
--  · Registra en auditoría
--  · Bloquea borrado de pagos y logs (siempre)
-- ============================================================

DELIMITER $$

CREATE PROCEDURE sp_soft_delete_seguro(
  IN  p_tabla       VARCHAR(64),
  IN  p_fila_id     BIGINT UNSIGNED,
  IN  p_usuario_id  BIGINT UNSIGNED,
  IN  p_motivo      VARCHAR(255),
  IN  p_ip          VARCHAR(45),
  OUT p_resultado   VARCHAR(200)
)
BEGIN
  DECLARE v_sql       TEXT;
  DECLARE v_existe    INT DEFAULT 0;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    SET p_resultado = 'ERROR: excepcion en soft delete.';
  END;

  -- Tablas absolutamente prohibidas para borrado (ni soft)
  IF p_tabla IN ('pagos','pago_estados_log','auditoria','pago_cuotas') THEN
    SET p_resultado = CONCAT('PROHIBIDO: la tabla ', p_tabla,
                             ' no admite ningún tipo de borrado.');
    LEAVE sp_soft_delete_seguro;
  END IF;

  IF p_motivo IS NULL OR CHAR_LENGTH(TRIM(p_motivo)) < 5 THEN
    SET p_resultado = 'ERROR: motivo obligatorio (min 5 caracteres).';
    LEAVE sp_soft_delete_seguro;
  END IF;

  -- Tablas permitidas para soft delete
  IF p_tabla NOT IN (
    'productos','ropa','alimentos_deportivos','clientes',
    'clientes_privado','direcciones','pedidos','reembolsos',
    'medios_pago','proveedores','stock'
  ) THEN
    SET p_resultado = CONCAT('ERROR: tabla no reconocida para soft delete: ', p_tabla);
    LEAVE sp_soft_delete_seguro;
  END IF;

  START TRANSACTION;

    -- Soft delete genérico (cada tabla tiene columna deleted_at)
    SET v_sql = CONCAT(
      'UPDATE `', p_tabla, '` ',
      'SET deleted_at = NOW(), version = version + 1 ',
      'WHERE id = ', p_fila_id,
      '  AND deleted_at IS NULL'
    );

    SET @_dyn_sql = v_sql;
    PREPARE stmt FROM @_dyn_sql;
    EXECUTE stmt;
    DEALLOCATE PREPARE stmt;

    IF ROW_COUNT() = 0 THEN
      ROLLBACK;
      SET p_resultado = 'AVISO: fila no encontrada o ya estaba borrada.';
      LEAVE sp_soft_delete_seguro;
    END IF;

    INSERT INTO auditoria
      (tabla, fila_id, accion, campo,
       valor_anterior, valor_nuevo, usuario_id, ip)
    VALUES
      (p_tabla, p_fila_id, 'DELETE', 'deleted_at',
       NULL, NOW(), p_usuario_id, p_ip);

  COMMIT;
  SET p_resultado = CONCAT('OK: soft delete aplicado en ', p_tabla,
                           ' id=', p_fila_id);

END$$
DELIMITER ;


-- ============================================================
-- BLOQUE I · VISTA SEGURA DE ESTADO DE PAGOS
--  Para que la app consulte sin acceso directo a la tabla
-- ============================================================

CREATE OR REPLACE VIEW v_estado_pagos AS
SELECT
  p.id             AS pago_id,
  p.pedido_id,
  p.estado         AS estado_actual,
  p.importe_total,
  p.moneda,
  -- Nunca exponemos referencia_psp en la vista general
  tp.nombre        AS tipo_pago,
  p.creado_en,
  -- Último evento del log
  (SELECT l.estado_nuevo
   FROM   pago_estados_log l
   WHERE  l.pago_id = p.id
   ORDER BY l.registrado_en DESC
   LIMIT 1)        AS ultimo_estado_log,
  (SELECT l.registrado_en
   FROM   pago_estados_log l
   WHERE  l.pago_id = p.id
   ORDER BY l.registrado_en DESC
   LIMIT 1)        AS ultimo_evento_en
FROM pagos       p
JOIN tipo_pagos  tp ON tp.id = p.tipo_pago_id;

GRANT SELECT ON ecommerce.v_estado_pagos TO 'ec_app'@'%';
GRANT SELECT ON ecommerce.v_estado_pagos TO 'ec_reader'@'%';


-- ============================================================
-- FIN DEL MÓDULO DE SEGURIDAD Y PAGOS
-- ============================================================
-- ============================================================
--  E-COMMERCE · MÓDULO V3
--  Añade sobre schema_v2:
--    · Origen / fabricante del producto
--    · Descripciones ricas (corta, larga, SEO)
--    · Imágenes (CDN + variantes)
--    · Etiquetas / Tags
--    · Categorías jerárquicas
--    · Rebajas y descuentos (campañas, cupones, reglas)
--    · Consultas optimizadas con índices compuestos y covering
--    · Vistas materializadas para catálogo + precios finales
-- ============================================================

USE ecommerce;

-- ============================================================
-- BLOQUE 1 · ORIGEN Y FABRICANTE
-- ============================================================

CREATE TABLE paises (
  codigo   CHAR(2)      NOT NULL PRIMARY KEY,   -- ISO 3166-1 alpha-2
  nombre   VARCHAR(100) NOT NULL,
  region   VARCHAR(80)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

INSERT INTO paises (codigo, nombre, region) VALUES
  ('ES','España','Europa'),('CN','China','Asia'),
  ('DE','Alemania','Europa'),('US','Estados Unidos','América'),
  ('PT','Portugal','Europa'),('IT','Italia','Europa'),
  ('IN','India','Asia'),('FR','Francia','Europa'),
  ('MA','Marruecos','África'),('TR','Turquía','Asia');

CREATE TABLE fabricantes (
  id               BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  nombre           VARCHAR(255)  NOT NULL,
  nombre_comercial VARCHAR(255),
  pais_codigo      CHAR(2)       NOT NULL,
  ciudad           VARCHAR(100),
  direccion        VARCHAR(500),
  website          VARCHAR(255),
  certificaciones  JSON,         -- ['ISO9001','OEKO-TEX','BSCI']
  activo           TINYINT(1)    NOT NULL DEFAULT 1,
  deleted_at       DATETIME      DEFAULT NULL,
  version          INT UNSIGNED  NOT NULL DEFAULT 0,
  creado_en        DATETIME(6)   NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_pais (pais_codigo),
  CONSTRAINT fk_fab_pais
    FOREIGN KEY (pais_codigo) REFERENCES paises(codigo)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;


-- ============================================================
-- BLOQUE 2 · CATEGORÍAS JERÁRQUICAS (árbol con Closure Table)
--  Permite: Deporte > Ropa > Camisetas
--  La Closure Table es el patrón más eficiente en MySQL
--  para árboles de profundidad variable sin CTEs recursivos.
-- ============================================================

CREATE TABLE categorias (
  id          BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  slug        VARCHAR(120)  NOT NULL UNIQUE,
  nombre      VARCHAR(120)  NOT NULL,
  descripcion VARCHAR(500),
  imagen_url  VARCHAR(500),
  activa      TINYINT(1)    NOT NULL DEFAULT 1,
  posicion    SMALLINT UNSIGNED DEFAULT 0,       -- orden visual
  deleted_at  DATETIME      DEFAULT NULL,
  creado_en   DATETIME(6)   NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_slug   (slug),
  INDEX idx_activa (activa)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- Closure Table: registra TODOS los ancestros de cada nodo
CREATE TABLE categorias_closure (
  ancestro_id    BIGINT UNSIGNED NOT NULL,
  descendiente_id BIGINT UNSIGNED NOT NULL,
  profundidad    TINYINT UNSIGNED NOT NULL DEFAULT 0,
  PRIMARY KEY (ancestro_id, descendiente_id),
  CONSTRAINT fk_cl_anc  FOREIGN KEY (ancestro_id)     REFERENCES categorias(id),
  CONSTRAINT fk_cl_desc FOREIGN KEY (descendiente_id) REFERENCES categorias(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;


-- ============================================================
-- BLOQUE 3 · PRODUCTOS ENRIQUECIDOS
--  ALTER sobre tabla existente + nuevas columnas
-- ============================================================

ALTER TABLE productos
  -- Origen y fabricante
  ADD COLUMN fabricante_id      BIGINT UNSIGNED DEFAULT NULL AFTER descripcion,
  ADD COLUMN pais_fabricacion   CHAR(2)         DEFAULT NULL AFTER fabricante_id,
  ADD COLUMN pais_origen        CHAR(2)         DEFAULT NULL AFTER pais_fabricacion,
  -- Descripciones ricas
  ADD COLUMN descripcion_corta  VARCHAR(500)    DEFAULT NULL AFTER pais_origen,
  ADD COLUMN descripcion_larga  LONGTEXT        DEFAULT NULL AFTER descripcion_corta,
  ADD COLUMN descripcion_seo    TEXT            DEFAULT NULL AFTER descripcion_larga,
  ADD COLUMN titulo_seo         VARCHAR(70)     DEFAULT NULL AFTER descripcion_seo,
  ADD COLUMN meta_keywords      VARCHAR(255)    DEFAULT NULL AFTER titulo_seo,
  -- Comercial
  ADD COLUMN precio_coste       DECIMAL(12,2)   DEFAULT NULL AFTER precio,
  ADD COLUMN precio_comparacion DECIMAL(12,2)   DEFAULT NULL AFTER precio_coste,
  ADD COLUMN ean                VARCHAR(13)     DEFAULT NULL AFTER sku,
  ADD COLUMN peso_kg            DECIMAL(8,3)    DEFAULT NULL AFTER ean,
  ADD COLUMN categoria_id       BIGINT UNSIGNED DEFAULT NULL AFTER categoria,
  ADD COLUMN destacado          TINYINT(1)      NOT NULL DEFAULT 0,
  ADD COLUMN nuevo              TINYINT(1)      NOT NULL DEFAULT 0,
  ADD COLUMN puntuacion_media   DECIMAL(3,2)    DEFAULT NULL,
  ADD COLUMN total_resenas      INT UNSIGNED    NOT NULL DEFAULT 0,
  -- Índices nuevos
  ADD INDEX idx_fabricante (fabricante_id),
  ADD INDEX idx_pais_fab   (pais_fabricacion),
  ADD INDEX idx_ean        (ean),
  ADD INDEX idx_destacado  (destacado, deleted_at),
  ADD INDEX idx_nuevo      (nuevo, deleted_at),
  -- Covering index para listado de catálogo (la consulta más frecuente)
  ADD INDEX idx_catalogo_covering
    (categoria_id, deleted_at, precio, id, nombre, sku),
  ADD CONSTRAINT fk_prod_fabricante
    FOREIGN KEY (fabricante_id) REFERENCES fabricantes(id),
  ADD CONSTRAINT fk_prod_pais_fab
    FOREIGN KEY (pais_fabricacion) REFERENCES paises(codigo),
  ADD CONSTRAINT fk_prod_pais_origen
    FOREIGN KEY (pais_origen) REFERENCES paises(codigo),
  ADD CONSTRAINT fk_prod_categoria
    FOREIGN KEY (categoria_id) REFERENCES categorias(id);


-- ============================================================
-- BLOQUE 4 · IMÁGENES DE PRODUCTO
--  Una imagen principal + galería + variantes por tamaño (CDN)
-- ============================================================

CREATE TABLE producto_imagenes (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  producto_id     BIGINT UNSIGNED NOT NULL,
  -- Posición y rol
  posicion        TINYINT UNSIGNED NOT NULL DEFAULT 0,
  es_principal    TINYINT(1)       NOT NULL DEFAULT 0,
  -- URLs CDN (almacenamos rutas relativas al CDN base)
  url_original    VARCHAR(500)     NOT NULL,
  url_thumb       VARCHAR(500),    -- ~150x150
  url_medium      VARCHAR(500),    -- ~600x600
  url_large       VARCHAR(500),    -- ~1200x1200
  url_webp        VARCHAR(500),    -- versión WebP optimizada
  -- Metadatos
  alt_text        VARCHAR(255)     CHARACTER SET utf8mb4,
  titulo          VARCHAR(255)     CHARACTER SET utf8mb4,
  ancho_px        SMALLINT UNSIGNED,
  alto_px         SMALLINT UNSIGNED,
  tamano_bytes    INT UNSIGNED,
  formato         ENUM('jpg','png','webp','avif','gif') DEFAULT 'jpg',
  -- Control
  deleted_at      DATETIME         DEFAULT NULL,
  creado_en       DATETIME(6)      NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_producto_pos  (producto_id, posicion),
  INDEX idx_principal     (producto_id, es_principal),
  CONSTRAINT fk_img_producto
    FOREIGN KEY (producto_id) REFERENCES productos(id) ON DELETE CASCADE
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- Imágenes por variante (color/talla específico)
CREATE TABLE variante_imagenes (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  imagen_id       BIGINT UNSIGNED NOT NULL,
  ropa_id         BIGINT UNSIGNED DEFAULT NULL,
  color           VARCHAR(50)     DEFAULT NULL,
  posicion        TINYINT UNSIGNED NOT NULL DEFAULT 0,
  CONSTRAINT fk_vi_imagen FOREIGN KEY (imagen_id) REFERENCES producto_imagenes(id),
  CONSTRAINT fk_vi_ropa   FOREIGN KEY (ropa_id)   REFERENCES ropa(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;


-- ============================================================
-- BLOQUE 5 · ETIQUETAS / TAGS
-- ============================================================

CREATE TABLE tags (
  id          BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  slug        VARCHAR(80) NOT NULL UNIQUE,
  nombre      VARCHAR(80) NOT NULL,
  color_hex   CHAR(7)     DEFAULT '#6b7280',
  INDEX idx_slug (slug)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

CREATE TABLE producto_tags (
  producto_id BIGINT UNSIGNED NOT NULL,
  tag_id      BIGINT UNSIGNED NOT NULL,
  PRIMARY KEY (producto_id, tag_id),
  CONSTRAINT fk_pt_producto FOREIGN KEY (producto_id) REFERENCES productos(id) ON DELETE CASCADE,
  CONSTRAINT fk_pt_tag      FOREIGN KEY (tag_id)      REFERENCES tags(id)      ON DELETE CASCADE
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;


-- ============================================================
-- BLOQUE 6 · RESEÑAS
-- ============================================================

CREATE TABLE resenas (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  producto_id     BIGINT UNSIGNED NOT NULL,
  cliente_id      BIGINT UNSIGNED NOT NULL,
  pedido_id       BIGINT UNSIGNED DEFAULT NULL,   -- verifica compra real
  puntuacion      TINYINT UNSIGNED NOT NULL,       -- 1-5
  titulo          VARCHAR(150)    CHARACTER SET utf8mb4,
  cuerpo          TEXT            CHARACTER SET utf8mb4,
  verificada      TINYINT(1)      NOT NULL DEFAULT 0,
  util_si         INT UNSIGNED    NOT NULL DEFAULT 0,
  util_no         INT UNSIGNED    NOT NULL DEFAULT 0,
  estado          ENUM('pendiente','publicada','rechazada') NOT NULL DEFAULT 'pendiente',
  deleted_at      DATETIME        DEFAULT NULL,
  creado_en       DATETIME(6)     NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_producto_estado (producto_id, estado, deleted_at),
  INDEX idx_cliente         (cliente_id),
  CONSTRAINT fk_res_producto FOREIGN KEY (producto_id) REFERENCES productos(id),
  CONSTRAINT fk_res_cliente  FOREIGN KEY (cliente_id)  REFERENCES clientes(id),
  CONSTRAINT chk_puntuacion  CHECK (puntuacion BETWEEN 1 AND 5)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;


-- ============================================================
-- BLOQUE 7 · SISTEMA DE DESCUENTOS Y REBAJAS
--
--  Arquitectura:
--  campanas_descuento  → define el "evento" (Black Friday, etc.)
--  reglas_descuento    → condiciones y tipo de descuento
--  producto_descuentos → enlace producto ↔ regla
--  cupones             → códigos de descuento por cliente
--  cupones_uso         → historial de uso (idempotente)
-- ============================================================

-- Campaña (contenedor del evento comercial)
CREATE TABLE campanas_descuento (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  nombre          VARCHAR(150)    NOT NULL,
  descripcion     VARCHAR(500),
  tipo            ENUM(
    'rebaja_temporada','black_friday','flash_sale',
    'liquidacion','bienvenida','fidelizacion','manual'
  ) NOT NULL DEFAULT 'manual',
  -- Ventana temporal
  inicio          DATETIME        NOT NULL,
  fin             DATETIME        NOT NULL,
  activa          TINYINT(1)      NOT NULL DEFAULT 1,
  -- Prioridad: si dos campañas aplican, gana la de mayor prioridad
  prioridad       TINYINT UNSIGNED NOT NULL DEFAULT 0,
  -- ¿Se puede acumular con otros descuentos?
  acumulable      TINYINT(1)      NOT NULL DEFAULT 0,
  deleted_at      DATETIME        DEFAULT NULL,
  version         INT UNSIGNED    NOT NULL DEFAULT 0,
  creado_en       DATETIME(6)     NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_activa_fechas (activa, inicio, fin),
  CONSTRAINT chk_fechas CHECK (fin > inicio)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- Regla de descuento (cómo se calcula)
CREATE TABLE reglas_descuento (
  id                  BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  campana_id          BIGINT UNSIGNED NOT NULL,
  nombre              VARCHAR(150)    NOT NULL,
  -- Tipo de descuento
  tipo_descuento      ENUM(
    'porcentaje',       -- 20% sobre precio
    'importe_fijo',     -- -5€
    'precio_especial',  -- precio fijo directo
    '2x1',
    '3x2',
    'envio_gratis',
    'regalo'
  ) NOT NULL DEFAULT 'porcentaje',
  valor               DECIMAL(10,2)   NOT NULL DEFAULT 0,   -- % o €
  precio_especial     DECIMAL(12,2)   DEFAULT NULL,
  -- Condiciones de aplicación
  minimo_importe      DECIMAL(12,2)   DEFAULT NULL,         -- mínimo carrito
  minimo_cantidad     INT UNSIGNED    DEFAULT NULL,         -- mínimo unidades
  maximo_descuento    DECIMAL(12,2)   DEFAULT NULL,         -- tope €
  -- Alcance
  aplica_a            ENUM('producto','categoria','carrito','envio') NOT NULL DEFAULT 'producto',
  -- Control
  activa              TINYINT(1)      NOT NULL DEFAULT 1,
  version             INT UNSIGNED    NOT NULL DEFAULT 0,
  CONSTRAINT fk_rd_campana
    FOREIGN KEY (campana_id) REFERENCES campanas_descuento(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- Enlace producto ↔ regla (qué productos tienen qué descuento)
CREATE TABLE producto_descuentos (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  producto_id     BIGINT UNSIGNED NOT NULL,
  regla_id        BIGINT UNSIGNED NOT NULL,
  -- Precio final precalculado (se recalcula por trigger/procedure)
  precio_rebajado DECIMAL(12,2)   NOT NULL,
  precio_original DECIMAL(12,2)   NOT NULL,
  ahorro          DECIMAL(12,2)   GENERATED ALWAYS AS
                    (precio_original - precio_rebajado) STORED,
  pct_descuento   DECIMAL(5,2)    GENERATED ALWAYS AS
                    (ROUND((precio_original - precio_rebajado) / precio_original * 100, 2)) STORED,
  version         INT UNSIGNED    NOT NULL DEFAULT 0,
  UNIQUE KEY uq_prod_regla (producto_id, regla_id),
  CONSTRAINT fk_pd_producto FOREIGN KEY (producto_id) REFERENCES productos(id),
  CONSTRAINT fk_pd_regla    FOREIGN KEY (regla_id)    REFERENCES reglas_descuento(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- Descuentos a nivel de categoría entera
CREATE TABLE categoria_descuentos (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  categoria_id    BIGINT UNSIGNED NOT NULL,
  regla_id        BIGINT UNSIGNED NOT NULL,
  version         INT UNSIGNED    NOT NULL DEFAULT 0,
  UNIQUE KEY uq_cat_regla (categoria_id, regla_id),
  CONSTRAINT fk_cd_categoria FOREIGN KEY (categoria_id) REFERENCES categorias(id),
  CONSTRAINT fk_cd_regla     FOREIGN KEY (regla_id)     REFERENCES reglas_descuento(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- ── CUPONES ──────────────────────────────────────────────────

CREATE TABLE cupones (
  id                  BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  codigo              VARCHAR(50)     NOT NULL UNIQUE,
  regla_id            BIGINT UNSIGNED NOT NULL,
  -- Restricciones de uso
  usos_maximos        INT UNSIGNED    DEFAULT NULL,   -- NULL = ilimitado
  usos_por_cliente    TINYINT UNSIGNED DEFAULT 1,
  usos_actuales       INT UNSIGNED    NOT NULL DEFAULT 0,
  -- Restricción de cliente
  cliente_id          BIGINT UNSIGNED DEFAULT NULL,   -- NULL = cualquiera
  -- Ventana temporal (puede diferir de la campaña)
  inicio              DATETIME        NOT NULL,
  fin                 DATETIME        NOT NULL,
  activo              TINYINT(1)      NOT NULL DEFAULT 1,
  deleted_at          DATETIME        DEFAULT NULL,
  version             INT UNSIGNED    NOT NULL DEFAULT 0,
  creado_en           DATETIME(6)     NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  INDEX idx_codigo    (codigo),
  INDEX idx_activo_fechas (activo, inicio, fin),
  CONSTRAINT fk_cup_regla    FOREIGN KEY (regla_id)   REFERENCES reglas_descuento(id),
  CONSTRAINT fk_cup_cliente  FOREIGN KEY (cliente_id) REFERENCES clientes(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- Historial de uso de cupones (append-only, no se borra)
CREATE TABLE cupones_uso (
  id          BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  cupon_id    BIGINT UNSIGNED NOT NULL,
  pedido_id   BIGINT UNSIGNED NOT NULL,
  cliente_id  BIGINT UNSIGNED NOT NULL,
  descuento_aplicado DECIMAL(12,2) NOT NULL,
  usado_en    DATETIME(6)     NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  UNIQUE KEY uq_cupon_pedido (cupon_id, pedido_id),
  CONSTRAINT fk_cu_cupon   FOREIGN KEY (cupon_id)   REFERENCES cupones(id),
  CONSTRAINT fk_cu_pedido  FOREIGN KEY (pedido_id)  REFERENCES pedidos(id),
  CONSTRAINT fk_cu_cliente FOREIGN KEY (cliente_id) REFERENCES clientes(id)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

-- Cupón aplicado en el pedido (referencia directa)
ALTER TABLE pedidos
  ADD COLUMN cupon_id       BIGINT UNSIGNED DEFAULT NULL AFTER moneda,
  ADD COLUMN descuento_cupon DECIMAL(12,2)  DEFAULT 0.00 AFTER cupon_id,
  ADD INDEX idx_cupon (cupon_id),
  ADD CONSTRAINT fk_ped_cupon FOREIGN KEY (cupon_id) REFERENCES cupones(id);


-- ============================================================
-- BLOQUE 8 · MATERIALIZED VIEW — CATÁLOGO CON PRECIO FINAL
--  La consulta más pesada del e-commerce es el listado de
--  productos con su precio rebajado activo. La precalculamos.
-- ============================================================

CREATE TABLE mv_catalogo_precios (
  producto_id       BIGINT UNSIGNED PRIMARY KEY,
  sku               VARCHAR(64),
  nombre            VARCHAR(255),
  categoria_id      BIGINT UNSIGNED,
  categoria_nombre  VARCHAR(120),
  fabricante_nombre VARCHAR(255),
  pais_fabricacion  CHAR(2),
  precio_original   DECIMAL(12,2),
  precio_final      DECIMAL(12,2),
  ahorro            DECIMAL(12,2),
  pct_descuento     DECIMAL(5,2),
  tiene_descuento   TINYINT(1),
  campana_nombre    VARCHAR(150),
  campana_fin       DATETIME,
  imagen_principal  VARCHAR(500),
  puntuacion_media  DECIMAL(3,2),
  total_resenas     INT UNSIGNED,
  stock_total       INT UNSIGNED,
  destacado         TINYINT(1),
  nuevo             TINYINT(1),
  calculado_en      DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
  -- Índices para todas las ordenaciones habituales de catálogo
  INDEX idx_categoria     (categoria_id, precio_final),
  INDEX idx_precio        (precio_final),
  INDEX idx_descuento     (tiene_descuento, pct_descuento),
  INDEX idx_puntuacion    (puntuacion_media DESC),
  INDEX idx_pais          (pais_fabricacion),
  INDEX idx_destacado     (destacado),
  INDEX idx_calculado     (calculado_en)
) ENGINE=InnoDB CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci
  COMMENT='Materialized View del catálogo con precio final calculado';

-- Procedure de refresco
DELIMITER $$
CREATE PROCEDURE sp_refresh_mv_catalogo()
BEGIN
  REPLACE INTO mv_catalogo_precios
  SELECT
    p.id,
    p.sku,
    p.nombre,
    p.categoria_id,
    cat.nombre                                   AS categoria_nombre,
    fab.nombre_comercial                         AS fabricante_nombre,
    p.pais_fabricacion,
    p.precio                                     AS precio_original,
    COALESCE(pd.precio_rebajado, p.precio)       AS precio_final,
    COALESCE(pd.ahorro, 0)                       AS ahorro,
    COALESCE(pd.pct_descuento, 0)               AS pct_descuento,
    IF(pd.id IS NOT NULL, 1, 0)                  AS tiene_descuento,
    camp.nombre                                  AS campana_nombre,
    camp.fin                                     AS campana_fin,
    img.url_medium                               AS imagen_principal,
    p.puntuacion_media,
    p.total_resenas,
    COALESCE(SUM(s.cantidad), 0)                AS stock_total,
    p.destacado,
    p.nuevo,
    NOW(6)
  FROM productos p
  LEFT JOIN categorias        cat  ON cat.id  = p.categoria_id
  LEFT JOIN fabricantes       fab  ON fab.id  = p.fabricante_id
  LEFT JOIN producto_imagenes img  ON img.producto_id = p.id
                                   AND img.es_principal = 1
                                   AND img.deleted_at IS NULL
  LEFT JOIN producto_descuentos pd ON pd.producto_id = p.id
  LEFT JOIN reglas_descuento    rd  ON rd.id = pd.regla_id AND rd.activa = 1
  LEFT JOIN campanas_descuento  camp ON camp.id = rd.campana_id
                                     AND camp.activa = 1
                                     AND NOW() BETWEEN camp.inicio AND camp.fin
  LEFT JOIN stock               s   ON s.producto_id = p.id
  WHERE p.deleted_at IS NULL
  GROUP BY
    p.id, p.sku, p.nombre, p.categoria_id, cat.nombre,
    fab.nombre_comercial, p.pais_fabricacion, p.precio,
    pd.precio_rebajado, pd.ahorro, pd.pct_descuento, pd.id,
    camp.nombre, camp.fin, img.url_medium,
    p.puntuacion_media, p.total_resenas, p.destacado, p.nuevo;
END$$

-- Refresco cada 15 min (precio es dato sensible en e-commerce)
CREATE EVENT IF NOT EXISTS ev_refresh_catalogo
  ON SCHEDULE EVERY 15 MINUTE
  DO CALL sp_refresh_mv_catalogo();

DELIMITER ;


-- ============================================================
-- BLOQUE 9 · CONSULTAS OPTIMIZADAS (con explicación)
-- ============================================================

-- ── Q1: LISTADO DE CATÁLOGO CON PRECIO FINAL ────────────────
-- Usa directamente la Materialized View. O(1) en vez de 6 JOINs.
-- Covering index: categoria_id, precio_final cubren ORDER BY y WHERE.

-- SELECT
--   producto_id, sku, nombre, categoria_nombre,
--   precio_original, precio_final, pct_descuento,
--   imagen_principal, puntuacion_media, stock_total
-- FROM mv_catalogo_precios
-- WHERE categoria_id = ?
--   AND stock_total  > 0
-- ORDER BY precio_final ASC
-- LIMIT 20 OFFSET ?;


-- ── Q2: DETALLE DE PRODUCTO (una sola query, sin N+1) ────────
-- Trae producto + imágenes JSON + tags JSON + fabricante + origen
-- en una única ida a la BD usando JSON_ARRAYAGG.

-- SELECT
--   p.id, p.sku, p.ean, p.nombre,
--   p.descripcion_corta, p.descripcion_larga,
--   p.precio, p.precio_comparacion,
--   p.titulo_seo, p.descripcion_seo,
--   f.nombre_comercial      AS fabricante,
--   f.certificaciones       AS certificaciones_fabricante,
--   pa_fab.nombre           AS pais_fabricacion,
--   pa_ori.nombre           AS pais_origen,
--   JSON_ARRAYAGG(
--     JSON_OBJECT(
--       'url_medium', img.url_medium,
--       'url_large',  img.url_large,
--       'url_webp',   img.url_webp,
--       'alt',        img.alt_text,
--       'posicion',   img.posicion
--     ) ORDER BY img.posicion
--   )                       AS imagenes,
--   JSON_ARRAYAGG(
--     JSON_OBJECT('slug', t.slug, 'nombre', t.nombre)
--   )                       AS tags
-- FROM productos             p
-- JOIN fabricantes           f     ON f.id         = p.fabricante_id
-- JOIN paises                pa_fab ON pa_fab.codigo = p.pais_fabricacion
-- LEFT JOIN paises           pa_ori ON pa_ori.codigo = p.pais_origen
-- LEFT JOIN producto_imagenes img   ON img.producto_id = p.id
--                                   AND img.deleted_at IS NULL
-- LEFT JOIN producto_tags    pt    ON pt.producto_id = p.id
-- LEFT JOIN tags             t     ON t.id           = pt.tag_id
-- WHERE p.id         = ?
--   AND p.deleted_at IS NULL
-- GROUP BY p.id, f.nombre_comercial, f.certificaciones,
--          pa_fab.nombre, pa_ori.nombre;


-- ── Q3: BUSCAR PRODUCTOS EN REBAJA ACTIVA ───────────────────
-- Usa idx_activa_fechas en campanas y idx_catalogo_covering en productos.

-- SELECT
--   mc.producto_id, mc.nombre, mc.precio_original,
--   mc.precio_final, mc.pct_descuento, mc.campana_nombre,
--   mc.campana_fin, mc.imagen_principal
-- FROM mv_catalogo_precios mc
-- WHERE mc.tiene_descuento = 1
--   AND mc.stock_total    > 0
-- ORDER BY mc.pct_descuento DESC
-- LIMIT 40;


-- ── Q4: VALIDAR CUPÓN (antes de aplicarlo al carrito) ───────
-- Verifica activo + fechas + usos totales + usos por cliente.
-- Índice: idx_codigo (lookup O(log n)), idx_activo_fechas.

-- SELECT
--   c.id, c.codigo, rd.tipo_descuento, rd.valor,
--   rd.minimo_importe, rd.maximo_descuento,
--   c.usos_maximos, c.usos_actuales,
--   c.usos_por_cliente,
--   (SELECT COUNT(*) FROM cupones_uso cu
--    WHERE cu.cupon_id   = c.id
--      AND cu.cliente_id = ?) AS usos_este_cliente
-- FROM cupones          c
-- JOIN reglas_descuento rd ON rd.id = c.regla_id AND rd.activa = 1
-- JOIN campanas_descuento camp ON camp.id = rd.campana_id
--   AND camp.activa = 1
--   AND NOW() BETWEEN camp.inicio AND camp.fin
-- WHERE c.codigo     = ?
--   AND c.activo     = 1
--   AND NOW() BETWEEN c.inicio AND c.fin
--   AND c.deleted_at IS NULL
--   AND (c.usos_maximos IS NULL OR c.usos_actuales < c.usos_maximos)
--   AND (c.cliente_id IS NULL  OR c.cliente_id = ?)
-- LIMIT 1;


-- ── Q5: HISTORIAL DE PRECIOS DE UN PRODUCTO ─────────────────
-- Reconstruye la línea de tiempo de precios usando historial temporal.

-- SELECT
--   ph.version,
--   ph.precio,
--   ph.valid_from,
--   ph.valid_to,
--   TIMESTAMPDIFF(DAY, ph.valid_from, ph.valid_to) AS dias_vigente
-- FROM productos_historial ph
-- WHERE ph.producto_id = ?
-- ORDER BY ph.valid_from DESC;


-- ── Q6: RANKING DE PRODUCTOS MÁS VENDIDOS POR CATEGORÍA ─────
-- Usa mv_ventas_producto (ya calculada) + join con categoría.
-- Sin esta MV sería un GROUP BY + SUM sobre detalle_pedido entero.

-- SELECT
--   mv.producto_id, mv.nombre, mv.categoria,
--   mv.total_unidades, mv.total_ingresos,
--   mc.precio_final, mc.pct_descuento
-- FROM mv_ventas_producto  mv
-- JOIN mv_catalogo_precios mc ON mc.producto_id = mv.producto_id
-- WHERE mv.categoria = ?
-- ORDER BY mv.total_ingresos DESC
-- LIMIT 10;


-- ── Q7: PRODUCTOS DE UN PAÍS DE FABRICACIÓN ─────────────────
-- Usa idx_pais en mv_catalogo_precios (cobertura total).

-- SELECT
--   mc.producto_id, mc.nombre, mc.fabricante_nombre,
--   mc.precio_final, mc.puntuacion_media,
--   pa.nombre AS pais
-- FROM mv_catalogo_precios mc
-- JOIN paises              pa ON pa.codigo = mc.pais_fabricacion
-- WHERE mc.pais_fabricacion = 'ES'
--   AND mc.stock_total      > 0
-- ORDER BY mc.puntuacion_media DESC
-- LIMIT 20;


-- ── Q8: RESUMEN DE DESCUENTOS ACTIVOS (panel admin) ──────────

-- SELECT
--   camp.nombre                     AS campana,
--   camp.inicio, camp.fin,
--   COUNT(DISTINCT pd.producto_id)  AS productos_en_rebaja,
--   AVG(pd.pct_descuento)           AS descuento_medio,
--   MAX(pd.pct_descuento)           AS descuento_maximo,
--   SUM(s.cantidad)                 AS stock_en_oferta
-- FROM campanas_descuento  camp
-- JOIN reglas_descuento    rd   ON rd.campana_id   = camp.id AND rd.activa = 1
-- JOIN producto_descuentos pd   ON pd.regla_id     = rd.id
-- JOIN stock               s    ON s.producto_id   = pd.producto_id
-- WHERE camp.activa = 1
--   AND NOW() BETWEEN camp.inicio AND camp.fin
-- GROUP BY camp.id, camp.nombre, camp.inicio, camp.fin
-- ORDER BY camp.prioridad DESC;


-- ============================================================
-- BLOQUE 10 · TRIGGER: RECALCULAR PUNTUACIÓN MEDIA
--  Tras cada INSERT/UPDATE en resenas actualiza el producto
--  para que mv_catalogo_precios lo recoja en el próximo refresco.
-- ============================================================

DELIMITER $$

CREATE TRIGGER trg_resenas_after_insert
AFTER INSERT ON resenas
FOR EACH ROW
BEGIN
  UPDATE productos
  SET
    puntuacion_media = (
      SELECT ROUND(AVG(puntuacion), 2)
      FROM resenas
      WHERE producto_id = NEW.producto_id
        AND estado = 'publicada'
        AND deleted_at IS NULL
    ),
    total_resenas = (
      SELECT COUNT(*)
      FROM resenas
      WHERE producto_id = NEW.producto_id
        AND estado = 'publicada'
        AND deleted_at IS NULL
    )
  WHERE id = NEW.producto_id;
END$$

CREATE TRIGGER trg_resenas_after_update
AFTER UPDATE ON resenas
FOR EACH ROW
BEGIN
  IF OLD.estado <> NEW.estado OR OLD.deleted_at <> NEW.deleted_at THEN
    UPDATE productos
    SET
      puntuacion_media = (
        SELECT ROUND(AVG(puntuacion), 2)
        FROM resenas
        WHERE producto_id = NEW.producto_id
          AND estado = 'publicada'
          AND deleted_at IS NULL
      ),
      total_resenas = (
        SELECT COUNT(*)
        FROM resenas
        WHERE producto_id = NEW.producto_id
          AND estado = 'publicada'
          AND deleted_at IS NULL
      )
    WHERE id = NEW.producto_id;
  END IF;
END$$

-- Auditar cambios de precio en producto_descuentos
CREATE TRIGGER trg_prod_desc_after_insert
AFTER INSERT ON producto_descuentos
FOR EACH ROW
BEGIN
  INSERT INTO auditoria
    (tabla, fila_id, accion, campo, valor_anterior, valor_nuevo)
  VALUES
    ('producto_descuentos', NEW.id, 'INSERT', 'precio_rebajado',
     CAST(NEW.precio_original AS CHAR),
     CAST(NEW.precio_rebajado AS CHAR));
END$$

DELIMITER ;


-- ============================================================
-- BLOQUE 11 · PERMISOS EXTENDIDOS A ec_app
-- ============================================================

GRANT SELECT ON ecommerce.mv_catalogo_precios   TO 'ec_app'@'%';
GRANT SELECT ON ecommerce.campanas_descuento     TO 'ec_app'@'%';
GRANT SELECT ON ecommerce.reglas_descuento       TO 'ec_app'@'%';
GRANT SELECT ON ecommerce.producto_descuentos    TO 'ec_app'@'%';
GRANT SELECT ON ecommerce.cupones                TO 'ec_app'@'%';
GRANT SELECT ON ecommerce.producto_imagenes      TO 'ec_app'@'%';
GRANT SELECT ON ecommerce.resenas                TO 'ec_app'@'%';
GRANT INSERT ON ecommerce.resenas                TO 'ec_app'@'%';
GRANT INSERT ON ecommerce.cupones_uso            TO 'ec_app'@'%';
GRANT SELECT ON ecommerce.fabricantes            TO 'ec_app'@'%';
GRANT SELECT ON ecommerce.paises                 TO 'ec_app'@'%';
GRANT SELECT ON ecommerce.categorias             TO 'ec_app'@'%';
GRANT SELECT ON ecommerce.tags                   TO 'ec_app'@'%';
GRANT EXECUTE ON PROCEDURE ecommerce.sp_refresh_mv_catalogo TO 'ec_admin'@'localhost';

FLUSH PRIVILEGES;

-- ============================================================
-- FIN MÓDULO V3
-- ============================================================