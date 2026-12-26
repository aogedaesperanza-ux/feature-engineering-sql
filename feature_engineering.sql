-- =============================================================================
-- Pre-entrega: Ingeniería de Features con SQL Analítico Avanzado
-- Escenario: E-commerce (Predicción de Abandono / Churn)
-- Objetivo: Transformar transacciones crudas en variables (features) por usuario
-- =============================================================================

WITH parametros AS (
    -- Definimos la fecha de corte para evitar sesgos temporales (data leakage)
    -- y asegurar reproducibilidad en el cálculo de Recency y ventanas móviles.
    SELECT DATE '2026-12-31' AS fecha_corte
),

pedidos_validos AS (
    -- Filtramos únicamente pedidos completados dentro de un horizonte válido
    SELECT
        u.user_id,
        o.order_id,
        CAST(o.order_date AS DATE) AS fecha_pedido,
        COALESCE(o.order_amount, 0.0) AS monto_pedido,
        DATE_TRUNC('month', CAST(o.order_date AS DATE)) AS mes_pedido
    FROM users AS u
    LEFT JOIN orders AS o
        ON u.user_id = o.user_id
        AND o.status = 'completed'
        AND CAST(o.order_date AS DATE) <= (SELECT fecha_corte FROM parametros)
),

gasto_mensual AS (
    -- Agregamos el gasto por usuario y por mes para calcular la tendencia (Trend)
    SELECT
        user_id,
        mes_pedido,
        SUM(monto_pedido) AS gasto_mes
    FROM pedidos_validos
    WHERE mes_pedido IS NOT NULL
    GROUP BY user_id, mes_pedido
),

tendencia_usuarios AS (
    -- Aplicamos FUNCIONES DE VENTANA (OVER / PARTITION BY)
    SELECT
        user_id,
        mes_pedido,
        gasto_mes,
        -- 1. Promedio histórico mensual del usuario
        AVG(gasto_mes) OVER (
            PARTITION BY user_id
        ) AS promedio_mensual_historico,
        -- 2. Gasto del mes inmediatamente anterior (comparación temporal)
        LAG(gasto_mes) OVER (
            PARTITION BY user_id
            ORDER BY mes_pedido
        ) AS gasto_mes_anterior,
        -- 3. Ranking para identificar el último mes con actividad de compra
        ROW_NUMBER() OVER (
            PARTITION BY user_id
            ORDER BY mes_pedido DESC
        ) AS orden_reciente
    FROM gasto_mensual
),

ultimo_delta AS (
    -- Nos quedamos con el registro más reciente por usuario y calculamos el Trend
    SELECT
        user_id,
        ROUND(gasto_mes - promedio_mensual_historico, 2) AS trend_delta_gasto,
        ROUND(gasto_mes - COALESCE(gasto_mes_anterior, 0.0), 2) AS delta_mes_contra_anterior
    FROM tendencia_usuarios
    WHERE orden_reciente = 1
),

metricas_rfm AS (
    -- Calculamos Recency, Frequency y Monetary con manejo explícito de nulos
    SELECT
        pv.user_id,
        -- Recency: días desde la última compra (si nunca compró, se asigna valor sentinela 999)
        COALESCE(
            DATEDIFF('day', MAX(pv.fecha_pedido), p.fecha_corte),
            999
        ) AS recency_dias,
        -- Frequency: cantidad de pedidos únicos
        COALESCE(COUNT(DISTINCT pv.order_id), 0) AS frequency_pedidos,
        -- Monetary: gasto total acumulado
        ROUND(COALESCE(SUM(pv.monto_pedido), 0.0), 2) AS monetary_total
    FROM pedidos_validos AS pv
    CROSS JOIN parametros AS p
    GROUP BY pv.user_id, p.fecha_corte
)

-- =============================================================================
-- Dataset final de entrenamiento (1 fila por usuario)
-- =============================================================================
SELECT
    rfm.user_id,
    rfm.recency_dias,
    rfm.frequency_pedidos,
    rfm.monetary_total,
    COALESCE(ud.trend_delta_gasto, 0.0) AS trend_delta_gasto,
    COALESCE(ud.delta_mes_contra_anterior, 0.0) AS delta_mes_contra_anterior,
    -- Variable auxiliar de segmentación para análisis rápido
    CASE
        WHEN rfm.recency_dias > 90 AND rfm.frequency_pedidos > 0 THEN 'Riesgo de Churn'
        WHEN rfm.frequency_pedidos = 0 THEN 'Sin Compras'
        ELSE 'Activo'
    END AS estado_actividad
FROM metricas_rfm AS rfm
LEFT JOIN ultimo_delta AS ud
    ON rfm.user_id = ud.user_id
ORDER BY rfm.recency_dias DESC, rfm.monetary_total DESC;
