-- Индексы, триггер, табличные функции и представления АИС авиакомпании.

-- ============================================================
-- Индексы
-- ============================================================
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'dbo.Flights') AND name = N'IX_Flights_Aircraft_Schedule')
    CREATE INDEX IX_Flights_Aircraft_Schedule
        ON dbo.Flights (aircraft_id, scheduled_departure)
        INCLUDE (scheduled_arrival, status, flight_number);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'dbo.ServiceOrders') AND name = N'IX_ServiceOrders_ContractDate')
    CREATE INDEX IX_ServiceOrders_ContractDate
        ON dbo.ServiceOrders (contract_id, status, performed_at);

IF EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'dbo.ServiceOrders') AND name = N'IX_ServiceOrders_Basis')
    DROP INDEX IX_ServiceOrders_Basis ON dbo.ServiceOrders;

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'dbo.ServiceOrders') AND name = N'IX_ServiceOrders_Flight')
    CREATE INDEX IX_ServiceOrders_Flight
        ON dbo.ServiceOrders (flight_id, status);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'dbo.Invoices') AND name = N'IX_Invoices_ContractPeriod')
    CREATE INDEX IX_Invoices_ContractPeriod
        ON dbo.Invoices (contract_id, status, period_start, period_end);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'dbo.PreflightChecks') AND name = N'IX_PreflightChecks_Flight')
    CREATE INDEX IX_PreflightChecks_Flight
        ON dbo.PreflightChecks (flight_id, checked_at DESC);
GO

-- ============================================================
-- Триггер обновления местоположения ВС при смене статуса рейса
-- ============================================================
DROP TRIGGER IF EXISTS dbo.trg_CrewMembers_StatusChanged;
GO

CREATE OR ALTER TRIGGER dbo.trg_Flights_StatusChanged
ON dbo.Flights
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT UPDATE(status) RETURN;

    ;WITH transitions AS (
        SELECT i.aircraft_id,
               i.status,
               i.arrival_airport_id,
               ROW_NUMBER() OVER (
                   PARTITION BY i.aircraft_id
                   ORDER BY CASE WHEN i.status = N'Выполняется' THEN 0 ELSE 1 END,
                            COALESCE(i.actual_arrival, i.scheduled_arrival) DESC,
                            i.id DESC
               ) AS rn
        FROM inserted i
        JOIN deleted d ON d.id = i.id
        WHERE i.aircraft_id IS NOT NULL
          AND i.status <> d.status
          AND (
              (d.status = N'Запланирован' AND i.status = N'Выполняется')
              OR (d.status = N'Выполняется' AND i.status = N'Завершен')
          )
    )
    UPDATE a
    SET current_airport_id = CASE
        WHEN t.status = N'Выполняется'
          OR EXISTS (SELECT 1 FROM dbo.Flights f WHERE f.aircraft_id = a.id AND f.status = N'Выполняется')
            THEN NULL
        ELSE t.arrival_airport_id
    END
    FROM dbo.Aircrafts a
    JOIN transitions t ON t.aircraft_id = a.id AND t.rn = 1;
END;
GO

-- ============================================================
-- Табличные функции доступности ресурсов и сверки счетов
-- ============================================================

-- Более ранние рейсы того же борта. При переносе используем новое время вылета.
CREATE OR ALTER FUNCTION dbo.fn_EarlierFlights(@aircraft_id int, @flight_id int, @departure datetime2)
RETURNS TABLE AS RETURN
(
    SELECT id FROM dbo.Flights
    WHERE aircraft_id = @aircraft_id AND id <> @flight_id AND status = N'Запланирован'
      AND (scheduled_departure < @departure OR (scheduled_departure = @departure AND id < @flight_id))
);
GO

-- Доступность ВС для рейса (NULL для дат — текущее расписание, иначе перенос).
CREATE OR ALTER FUNCTION dbo.fn_AircraftAvailability(@flight_id int, @departure datetime2, @arrival datetime2)
RETURNS TABLE AS RETURN
(
    SELECT a.id, a.tail_number, a.aircraft_type_id, a.current_airport_id, a.status,
           CASE WHEN a.aircraft_type_id = f.aircraft_type_id THEN 1 ELSE 0 END AS type_ok,
           CASE WHEN a.status = N'Готов к вылету' THEN 1 ELSE 0 END AS ready,
           -- Между рейсами одного борта требуется минимум 1 час перерыва.
           CASE WHEN EXISTS (
               SELECT 1 FROM dbo.Flights other
               WHERE other.aircraft_id = a.id AND other.id <> f.id AND other.status <> N'Отменен'
                 AND other.scheduled_departure < DATEADD(hour, 1, COALESCE(@arrival, f.scheduled_arrival))
                 AND other.scheduled_arrival > DATEADD(hour, -1, COALESCE(@departure, f.scheduled_departure))
           ) THEN 1 ELSE 0 END AS busy
    FROM dbo.Flights f CROSS JOIN dbo.Aircrafts a
    WHERE f.id = @flight_id
);
GO

-- Доступность экипажа для рейса (допуск к типу ВС, 12-часовой отдых).
CREATE OR ALTER FUNCTION dbo.fn_CrewAvailability(@flight_id int, @departure datetime2, @arrival datetime2)
RETURNS TABLE AS RETURN
(
    SELECT c.id, c.full_name, c.position,
           CASE WHEN c.position <> N'Пилот' OR EXISTS (
               SELECT 1 FROM dbo.CrewQualifications q
               WHERE q.crew_member_id = c.id AND q.aircraft_type_id = f.aircraft_type_id
           ) THEN 1 ELSE 0 END AS qualified,
           CASE WHEN EXISTS (
               SELECT 1 FROM dbo.FlightCrewAssignments a
               JOIN dbo.Flights other ON other.id = a.flight_id
               WHERE a.crew_member_id = c.id AND other.id <> f.id AND other.status <> N'Отменен'
                 AND other.scheduled_departure < DATEADD(hour, 12, COALESCE(@arrival, f.scheduled_arrival))
                 AND other.scheduled_arrival > DATEADD(hour, -12, COALESCE(@departure, f.scheduled_departure))
           ) THEN 1 ELSE 0 END AS busy
    FROM dbo.Flights f CROSS JOIN dbo.CrewMembers c
    WHERE f.id = @flight_id
);
GO

-- Автоматическая сверка счёта с принятыми услугами договора за расчётный период.
-- У каждой услуги в договоре один фиксированный тариф, поэтому достаточно сопоставления по service_id.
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

-- ============================================================
-- Представления (12 шт.)
-- ============================================================

DROP VIEW IF EXISTS dbo.v_MaintenanceRecords;
GO

CREATE OR ALTER VIEW dbo.v_FlightCrewStats AS
SELECT a.flight_id,
       SUM(CASE WHEN c.position = N'Пилот' THEN 1 ELSE 0 END) AS pilots,
       SUM(CASE WHEN c.position = N'Бортпроводник' THEN 1 ELSE 0 END) AS attendants
FROM dbo.FlightCrewAssignments a
JOIN dbo.CrewMembers c ON c.id = a.crew_member_id
GROUP BY a.flight_id;
GO

CREATE OR ALTER VIEW dbo.v_FlightCrew AS
SELECT a.flight_id, c.id, c.full_name, c.position
FROM dbo.FlightCrewAssignments a
JOIN dbo.CrewMembers c ON c.id = a.crew_member_id;
GO

CREATE OR ALTER VIEW dbo.v_AircraftFleet AS
SELECT a.id, a.tail_number, a.aircraft_type_id, a.current_airport_id, a.status,
       t.name AS type_name,
       ap.iata_code AS current_airport_iata,
       ap.name AS current_airport_name,
       ap.city AS current_airport_city
FROM dbo.Aircrafts a
JOIN dbo.AircraftTypes t ON t.id = a.aircraft_type_id
LEFT JOIN dbo.Airports ap ON ap.id = a.current_airport_id;
GO

CREATE OR ALTER VIEW dbo.v_CrewQualifications AS
SELECT q.crew_member_id, t.id AS type_id, t.name
FROM dbo.CrewQualifications q
JOIN dbo.AircraftTypes t ON t.id = q.aircraft_type_id;
GO

CREATE OR ALTER VIEW dbo.v_FlightRoutes AS
SELECT f.id, f.flight_number, f.departure_airport_id, f.arrival_airport_id,
       f.aircraft_type_id, f.aircraft_id, f.scheduled_departure, f.scheduled_arrival,
       f.actual_departure, f.actual_arrival,
       f.status, f.change_reason, f.needs_aircraft_replacement,
       f.preflight_check_id,
       COALESCE(pc.is_passed, CAST(0 AS BIT)) AS preflight_check_passed,
       pc.malfunction_id AS preflight_malfunction_id,
       pc.checked_at AS preflight_check_at,
       pc.checked_by AS preflight_check_by,
       up.full_name AS preflight_check_by_name,
       CASE WHEN f.status = N'Запланирован' AND EXISTS (
           SELECT 1 FROM dbo.fn_EarlierFlights(f.aircraft_id, f.id, f.scheduled_departure)
       ) THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END AS has_earlier_scheduled_flight,
       f.ground_service_completed, f.ground_service_completed_at, f.ground_service_completed_by,
       u.full_name AS ground_service_completed_by_name,
       COALESCE(gs.total_orders, 0) AS ground_orders_total,
       COALESCE(gs.open_orders, 0) AS ground_orders_open,
       COALESCE(gs.departure_orders, 0) AS ground_orders_departure,
       COALESCE(gs.departure_pending, 0) AS ground_orders_departure_pending,
       CASE
           WHEN f.ground_service_completed = 1 THEN N'Завершено'
           WHEN gs.departure_orders > 0 THEN N'В процессе'
           ELSE N'Не начато'
       END AS ground_service_status,
       CASE
           WHEN gs.arrival_orders = 0 THEN N'Нет заявок'
           WHEN f.status <> N'Завершен' THEN N'Запланировано'
           WHEN gs.arrival_open > 0 THEN N'В процессе'
           WHEN gs.arrival_performed > 0 THEN N'Выполнено'
           ELSE N'Завершено'
       END AS arrival_service_status,
       dep.iata_code AS departure_iata, dep.name AS departure_name, dep.city AS departure_city,
       arr.iata_code AS arrival_iata, arr.name AS arrival_name, arr.city AS arrival_city,
       t.name AS aircraft_type_name, t.passenger_capacity,
       b.tail_number, b.aircraft_type_id AS assigned_aircraft_type_id,
       b.status AS aircraft_status,
       b.current_airport_id AS aircraft_current_airport_id,
       ac_ap.iata_code AS aircraft_current_airport_iata,
       ac_ap.city AS aircraft_current_airport_city,
       t.required_pilots AS pilots_required,
       t.required_attendants AS attendants_required,
       COALESCE(stats.pilots, 0) AS pilots, COALESCE(stats.attendants, 0) AS attendants
FROM dbo.Flights f
JOIN dbo.Airports dep ON dep.id = f.departure_airport_id
JOIN dbo.Airports arr ON arr.id = f.arrival_airport_id
JOIN dbo.AircraftTypes t ON t.id = f.aircraft_type_id
LEFT JOIN dbo.Aircrafts b ON b.id = f.aircraft_id
LEFT JOIN dbo.Airports ac_ap ON ac_ap.id = b.current_airport_id
LEFT JOIN dbo.PreflightChecks pc ON pc.id = f.preflight_check_id
LEFT JOIN dbo.Users u ON u.id = f.ground_service_completed_by
LEFT JOIN dbo.Users up ON up.id = pc.checked_by
LEFT JOIN dbo.v_FlightCrewStats stats ON stats.flight_id = f.id
OUTER APPLY (
    SELECT COUNT(*) AS total_orders,
           COUNT(CASE WHEN c.airport_id = route.departure_airport_id AND so.aircraft_id = route.aircraft_id AND so.status <> N'Отменена' THEN 1 END) AS departure_orders,
           COUNT(CASE WHEN c.airport_id = route.departure_airport_id AND so.aircraft_id = route.aircraft_id AND so.status = N'Оформлена' THEN 1 END) AS departure_pending,
           COUNT(CASE WHEN c.airport_id = route.arrival_airport_id AND so.status <> N'Отменена' THEN 1 END) AS arrival_orders,
           COUNT(CASE WHEN c.airport_id = route.arrival_airport_id AND so.status = N'Оформлена' THEN 1 END) AS arrival_open,
           COUNT(CASE WHEN c.airport_id = route.arrival_airport_id AND so.status = N'Выполнена' THEN 1 END) AS arrival_performed,
           SUM(CASE WHEN so.status = N'Оформлена' THEN 1 ELSE 0 END) AS open_orders
    FROM dbo.ServiceOrders so
    JOIN dbo.Contracts c ON c.id = so.contract_id
    JOIN dbo.Flights route ON route.id = so.flight_id
    WHERE so.flight_id = f.id
) gs;
GO

CREATE OR ALTER VIEW dbo.v_PreflightChecks AS
SELECT pc.id, pc.flight_id, pc.aircraft_id, pc.checked_by, pc.checked_at,
       pc.fuselage_ok, pc.wings_ok, pc.landing_gear_ok, pc.engines_ok,
       pc.hydraulics_ok, pc.lighting_ok, pc.is_passed, pc.comment,
       pc.malfunction_id,
       mf.severity AS malfunction_severity,
       mf.status AS malfunction_status,
       mf.description AS malfunction_description,
       f.flight_number, f.departure_airport_id,
       dep.iata_code AS airport_iata, dep.name AS airport_name, dep.city AS airport_city,
       a.tail_number, t.name AS aircraft_type_name,
       u.full_name AS checked_by_name
FROM dbo.PreflightChecks pc
JOIN dbo.Flights f ON f.id = pc.flight_id
JOIN dbo.Airports dep ON dep.id = f.departure_airport_id
JOIN dbo.Aircrafts a ON a.id = pc.aircraft_id
JOIN dbo.AircraftTypes t ON t.id = a.aircraft_type_id
JOIN dbo.Users u ON u.id = pc.checked_by
LEFT JOIN dbo.Malfunctions mf ON mf.id = pc.malfunction_id;
GO

CREATE OR ALTER VIEW dbo.v_Malfunctions AS
SELECT m.id, m.aircraft_id, m.reported_at, m.description,
       m.severity, m.status, m.resolved_at,
       m.resolution_description, m.resolution_doc_number,
       m.resolved_by, u.full_name AS resolved_by_name,
       a.tail_number,
       a.current_airport_id AS aircraft_airport_id,
       ap.iata_code AS aircraft_airport_iata
FROM dbo.Malfunctions m
JOIN dbo.Aircrafts a ON a.id = m.aircraft_id
LEFT JOIN dbo.Airports ap ON ap.id = a.current_airport_id
LEFT JOIN dbo.Users u ON u.id = m.resolved_by;
GO

CREATE OR ALTER VIEW dbo.v_Contracts AS
SELECT c.id, c.contract_number, c.contractor_id, c.airport_id,
       c.start_date, c.end_date, c.notes,
       CASE
           WHEN CAST(DATEADD(hour, 3, SYSUTCDATETIME()) AS DATE) < c.start_date THEN N'Не вступил в силу'
           WHEN CAST(DATEADD(hour, 3, SYSUTCDATETIME()) AS DATE) > c.end_date THEN N'Истёк'
           ELSE N'Действует'
       END AS status,
       ct.name AS contractor_name, ct.contact_info AS contractor_contact,
       ap.iata_code AS airport_iata, ap.name AS airport_name, ap.city AS airport_city,
       CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.ServiceOrders WHERE contract_id = c.id)
              AND NOT EXISTS (SELECT 1 FROM dbo.Invoices WHERE contract_id = c.id)
            THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END AS can_edit_or_delete
FROM dbo.Contracts c
JOIN dbo.Contractors ct ON ct.id = c.contractor_id
JOIN dbo.Airports ap ON ap.id = c.airport_id;
GO

CREATE OR ALTER VIEW dbo.v_ContractServices AS
SELECT cs.id, cs.contract_id, cs.service_id, cs.price,
       s.name AS service_name, s.unit AS service_unit,
       c.contract_number, c.contractor_id, ct.name AS contractor_name,
       c.airport_id, ap.iata_code AS airport_iata, ap.city AS airport_city
FROM dbo.ContractServices cs
JOIN dbo.Services s ON s.id = cs.service_id
JOIN dbo.Contracts c ON c.id = cs.contract_id
JOIN dbo.Contractors ct ON ct.id = c.contractor_id
JOIN dbo.Airports ap ON ap.id = c.airport_id;
GO

CREATE OR ALTER VIEW dbo.v_ServiceOrders AS
SELECT o.id,
       N'НО-' + CONVERT(nvarchar(10), o.id) AS order_number,
       o.flight_id, o.aircraft_id, o.contract_id, o.planned_date, o.status,
       o.created_by, uc.full_name AS created_by_name, o.created_at, o.notes,
       o.performed_at, o.performed_by, up.full_name AS performed_by_name,
       o.acceptance_doc_number, o.accepted_at,
       o.accepted_by, ua.full_name AS accepted_by_name, o.cancel_reason,
       a.tail_number, atype.name AS aircraft_type_name,
       c.contract_number,
       ct.id AS contractor_id, ct.name AS contractor_name,
       ap.id AS airport_id, ap.iata_code AS airport_iata, ap.name AS airport_name, ap.city AS airport_city,
       f.flight_number, f.scheduled_departure, f.scheduled_arrival, f.status AS flight_status,
       f.aircraft_id AS flight_aircraft_id,
       COALESCE(pc.is_passed, CAST(0 AS BIT)) AS flight_preflight_passed,
       CASE WHEN c.airport_id = f.arrival_airport_id THEN 1 ELSE 0 END AS is_arrival,
       dep.iata_code AS flight_dep_iata, arr.iata_code AS flight_arr_iata,
       COALESCE(it.planned_total, CAST(0 AS DECIMAL(12,2))) AS planned_total,
       CASE WHEN o.status = N'Завершена' THEN COALESCE(it.raw_actual_total, CAST(0 AS DECIMAL(12,2))) ELSE CAST(0 AS DECIMAL(12,2)) END AS actual_total,
       CASE WHEN o.status = N'Завершена' AND EXISTS (
           SELECT 1 FROM dbo.Invoices inv
           WHERE inv.contract_id = o.contract_id
             AND inv.status = N'Согласован'
             AND CAST(o.performed_at AS date) BETWEEN inv.period_start AND inv.period_end
       ) THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END AS locked_by_invoice
FROM dbo.ServiceOrders o
JOIN dbo.Aircrafts a ON a.id = o.aircraft_id
JOIN dbo.AircraftTypes atype ON atype.id = a.aircraft_type_id
JOIN dbo.Contracts c ON c.id = o.contract_id
JOIN dbo.Contractors ct ON ct.id = c.contractor_id
JOIN dbo.Airports ap ON ap.id = c.airport_id
JOIN dbo.Users uc ON uc.id = o.created_by
JOIN dbo.Flights f ON f.id = o.flight_id
JOIN dbo.Airports dep ON dep.id = f.departure_airport_id
JOIN dbo.Airports arr ON arr.id = f.arrival_airport_id
LEFT JOIN dbo.Users up ON up.id = o.performed_by
LEFT JOIN dbo.Users ua ON ua.id = o.accepted_by
LEFT JOIN dbo.PreflightChecks pc ON pc.id = f.preflight_check_id
OUTER APPLY (
    SELECT SUM(ROUND(soi.ordered_qty * cs.price, 2)) AS planned_total,
           SUM(ROUND(COALESCE(soi.actual_qty, 0) * cs.price, 2)) AS raw_actual_total
    FROM dbo.ServiceOrderItems soi
    JOIN dbo.ContractServices cs ON cs.id = soi.contract_service_id
    WHERE soi.order_id = o.id
) it;
GO

CREATE OR ALTER VIEW dbo.v_ServiceOrderItems AS
SELECT i.id, i.order_id, cs.service_id, s.name AS service_name, s.unit AS service_unit,
       i.ordered_qty, cs.price,
       CAST(ROUND(i.ordered_qty * cs.price, 2) AS DECIMAL(12,2)) AS planned_amount,
       i.actual_qty,
       CAST(ROUND(i.actual_qty * cs.price, 2) AS DECIMAL(12,2)) AS actual_amount,
       i.contract_service_id, i.discrepancy_reason,
       i.correction_reason, i.corrected_by, u.full_name AS corrected_by_name, i.corrected_at
FROM dbo.ServiceOrderItems i
JOIN dbo.ContractServices cs ON cs.id = i.contract_service_id
JOIN dbo.Services s ON s.id = cs.service_id
LEFT JOIN dbo.Users u ON u.id = i.corrected_by;
GO

CREATE OR ALTER VIEW dbo.v_Invoices AS
SELECT i.id, i.invoice_number, i.invoice_date, i.contract_id,
       i.period_start, i.period_end, i.status,
       i.created_by, uc.full_name AS created_by_name, i.created_at,
       i.reviewed_by, i.reviewed_at,
       i.rejection_reason, i.notes,
       c.contract_number, c.contractor_id, ct.name AS contractor_name,
       c.airport_id, ap.iata_code AS airport_iata, ap.city AS airport_city,
       COALESCE(rec.expected_total, CAST(0 AS DECIMAL(12,2))) AS expected_total,
       COALESCE(rec.billed_total, CAST(0 AS DECIMAL(12,2))) AS billed_total,
       COALESCE(rec.diff_total, CAST(0 AS DECIMAL(12,2))) AS diff_total,
       COALESCE(rec.discrepancy_rows, 0) AS discrepancy_rows,
       CASE WHEN COALESCE(rec.discrepancy_rows, 0) > 0 THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END AS has_discrepancies
FROM dbo.Invoices i
JOIN dbo.Contracts c ON c.id = i.contract_id
JOIN dbo.Contractors ct ON ct.id = c.contractor_id
JOIN dbo.Airports ap ON ap.id = c.airport_id
JOIN dbo.Users uc ON uc.id = i.created_by
OUTER APPLY (
    SELECT SUM(r.expected_amount) AS expected_total,
           SUM(r.billed_amount) AS billed_total,
           SUM(r.diff_amount) AS diff_total,
           SUM(CASE WHEN r.match_status <> N'Совпадает' THEN 1 ELSE 0 END) AS discrepancy_rows
    FROM dbo.fn_ReconcileInvoice(i.id) r
) rec;
GO
