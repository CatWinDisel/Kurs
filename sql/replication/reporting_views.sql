-- ============================================================
-- 4. Объекты отчётности на подписчике AirlineAIS_Reporting
--    (табличная функция сверки и 2 представления для UC-17)
-- ============================================================

USE AirlineAIS_Reporting;
GO

CREATE OR ALTER FUNCTION dbo.fn_ReconcileInvoice(@invoice_id int)
RETURNS TABLE AS RETURN
(
    WITH exp AS (
        SELECT cs.service_id, s.name AS service_name, s.unit,
               CAST(SUM(i.actual_qty) AS DECIMAL(10,3)) AS qty,
               MAX(cs.price) AS price,
               CAST(SUM(ROUND(i.actual_qty * cs.price, 2)) AS DECIMAL(12,2)) AS amount
        FROM dbo.Invoices inv
        JOIN dbo.ServiceOrders o
          ON o.contract_id = inv.contract_id
         AND o.status = N'Завершена'
         AND CAST(o.performed_at AS date) BETWEEN inv.period_start AND inv.period_end
        JOIN dbo.ServiceOrderItems i ON i.order_id = o.id AND i.actual_qty > 0
        JOIN dbo.ContractServices cs ON cs.id = i.contract_service_id
        JOIN dbo.Services s ON s.id = cs.service_id
        WHERE inv.id = @invoice_id
        GROUP BY cs.service_id, s.name, s.unit
    ),
    bil AS (
        SELECT ii.service_id,
               s.name AS service_name, s.unit,
               ii.billed_qty AS qty,
               ii.billed_price AS price,
               CAST(ROUND(ii.billed_qty * ii.billed_price, 2) AS DECIMAL(12,2)) AS amount
        FROM dbo.InvoiceItems ii
        JOIN dbo.Services s ON s.id = ii.service_id
        WHERE ii.invoice_id = @invoice_id
    )
    SELECT COALESCE(e.service_id, b.service_id) AS service_id,
           COALESCE(e.service_name, b.service_name) AS service_name,
           COALESCE(e.unit, b.unit) AS unit,
           COALESCE(e.qty, CAST(0 AS DECIMAL(10,3))) AS expected_qty,
           e.price AS expected_price,
           COALESCE(e.amount, CAST(0 AS DECIMAL(12,2))) AS expected_amount,
           COALESCE(b.qty, CAST(0 AS DECIMAL(10,3))) AS billed_qty,
           b.price AS billed_price,
           COALESCE(b.amount, CAST(0 AS DECIMAL(12,2))) AS billed_amount,
           CAST(COALESCE(b.qty, 0) - COALESCE(e.qty, 0) AS DECIMAL(10,3)) AS diff_qty,
           CAST(COALESCE(b.amount, 0) - COALESCE(e.amount, 0) AS DECIMAL(12,2)) AS diff_amount,
           CASE
               WHEN e.service_id IS NULL THEN N'Лишняя позиция'
               WHEN b.service_id IS NULL THEN N'Отсутствует в счёте'
               WHEN e.qty = b.qty AND e.price = b.price AND e.amount = b.amount THEN N'Совпадает'
               WHEN e.qty <> b.qty AND e.price = b.price THEN N'Расхождение по объёму'
               WHEN e.qty = b.qty AND e.price <> b.price THEN N'Расхождение по тарифу'
               ELSE N'Расхождение по объёму и тарифу'
           END AS match_status
    FROM exp e
    FULL OUTER JOIN bil b ON b.service_id = e.service_id
);
GO

CREATE OR ALTER VIEW dbo.v_ServiceOrders AS
SELECT o.id, o.flight_id, o.contract_id, o.status, o.performed_at,
       c.contractor_id, ct.name AS contractor_name,
       f.flight_number, f.scheduled_departure, f.status AS flight_status,
       dep.iata_code AS flight_dep_iata, arr.iata_code AS flight_arr_iata,
       COALESCE(it.planned_total, CAST(0 AS DECIMAL(12,2))) AS planned_total,
       CASE WHEN o.status = N'Завершена'
            THEN COALESCE(it.raw_actual_total, CAST(0 AS DECIMAL(12,2)))
            ELSE CAST(0 AS DECIMAL(12,2)) END AS actual_total
FROM dbo.ServiceOrders o
JOIN dbo.Contracts c ON c.id = o.contract_id
JOIN dbo.Contractors ct ON ct.id = c.contractor_id
JOIN dbo.Flights f ON f.id = o.flight_id
JOIN dbo.Airports dep ON dep.id = f.departure_airport_id
JOIN dbo.Airports arr ON arr.id = f.arrival_airport_id
OUTER APPLY (
    SELECT SUM(ROUND(soi.ordered_qty * cs.price, 2)) AS planned_total,
           SUM(ROUND(COALESCE(soi.actual_qty, 0) * cs.price, 2)) AS raw_actual_total
    FROM dbo.ServiceOrderItems soi
    JOIN dbo.ContractServices cs ON cs.id = soi.contract_service_id
    WHERE soi.order_id = o.id
) it;
GO

CREATE OR ALTER VIEW dbo.v_Invoices AS
SELECT i.id, i.invoice_number, i.invoice_date, i.contract_id,
       i.period_start, i.period_end, i.status, i.rejection_reason,
       c.contract_number, c.contractor_id, ct.name AS contractor_name,
       ap.iata_code AS airport_iata,
       COALESCE(rec.expected_total, CAST(0 AS DECIMAL(12,2))) AS expected_total,
       COALESCE(rec.billed_total, CAST(0 AS DECIMAL(12,2))) AS billed_total,
       COALESCE(rec.diff_total, CAST(0 AS DECIMAL(12,2))) AS diff_total,
       CASE WHEN COALESCE(rec.discrepancy_rows, 0) > 0 THEN CAST(1 AS BIT)
            ELSE CAST(0 AS BIT) END AS has_discrepancies
FROM dbo.Invoices i
JOIN dbo.Contracts c ON c.id = i.contract_id
JOIN dbo.Contractors ct ON ct.id = c.contractor_id
JOIN dbo.Airports ap ON ap.id = c.airport_id
OUTER APPLY (
    SELECT SUM(r.expected_amount) AS expected_total,
           SUM(r.billed_amount) AS billed_total,
           SUM(r.diff_amount) AS diff_total,
           SUM(CASE WHEN r.match_status <> N'Совпадает' THEN 1 ELSE 0 END) AS discrepancy_rows
    FROM dbo.fn_ReconcileInvoice(i.id) r
) rec;
GO
