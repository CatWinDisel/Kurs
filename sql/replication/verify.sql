-- ============================================================
-- 5. Проверка результатов синхронизации (AirlineAIS -> AirlineAIS_Reporting)
-- ============================================================

USE AirlineAIS;
GO

-- 5.1 Состав публикации и подписок (должно быть 10 статей)
SELECT p.name AS publication,
       a.name AS article,
       a.filter_clause,
       s.dest_db,
       s.status
FROM dbo.syspublications p
JOIN dbo.sysarticles a ON a.pubid = p.pubid
JOIN dbo.syssubscriptions s ON s.artid = a.artid
WHERE p.name = N'AirlineAIS_Reports'
  AND s.dest_db = N'AirlineAIS_Reporting'
ORDER BY a.name;

IF @@ROWCOUNT <> 10
    THROW 51000, N'Ожидается 10 статей подписки.', 1;
GO

-- 5.2 Сравнение числа строк (с учётом горизонтальной фрагментации)
SELECT N'Airports' AS table_name,
       (SELECT COUNT(*) FROM AirlineAIS.dbo.Airports) AS publisher_rows,
       (SELECT COUNT(*) FROM AirlineAIS_Reporting.dbo.Airports) AS subscriber_rows
UNION ALL
SELECT N'Flights',
       (SELECT COUNT(*) FROM AirlineAIS.dbo.Flights),
       (SELECT COUNT(*) FROM AirlineAIS_Reporting.dbo.Flights)
UNION ALL
SELECT N'Contractors',
       (SELECT COUNT(*) FROM AirlineAIS.dbo.Contractors),
       (SELECT COUNT(*) FROM AirlineAIS_Reporting.dbo.Contractors)
UNION ALL
SELECT N'Contracts',
       (SELECT COUNT(*) FROM AirlineAIS.dbo.Contracts),
       (SELECT COUNT(*) FROM AirlineAIS_Reporting.dbo.Contracts)
UNION ALL
SELECT N'Services',
       (SELECT COUNT(*) FROM AirlineAIS.dbo.Services),
       (SELECT COUNT(*) FROM AirlineAIS_Reporting.dbo.Services)
UNION ALL
SELECT N'ContractServices',
       (SELECT COUNT(*) FROM AirlineAIS.dbo.ContractServices),
       (SELECT COUNT(*) FROM AirlineAIS_Reporting.dbo.ContractServices)
UNION ALL
SELECT N'ServiceOrders (status = Завершена)',
       (SELECT COUNT(*) FROM AirlineAIS.dbo.ServiceOrders WHERE status = N'Завершена'),
       (SELECT COUNT(*) FROM AirlineAIS_Reporting.dbo.ServiceOrders)
UNION ALL
SELECT N'ServiceOrderItems (actual_qty IS NOT NULL)',
       (SELECT COUNT(*) FROM AirlineAIS.dbo.ServiceOrderItems WHERE actual_qty IS NOT NULL),
       (SELECT COUNT(*) FROM AirlineAIS_Reporting.dbo.ServiceOrderItems)
UNION ALL
SELECT N'Invoices',
       (SELECT COUNT(*) FROM AirlineAIS.dbo.Invoices),
       (SELECT COUNT(*) FROM AirlineAIS_Reporting.dbo.Invoices)
UNION ALL
SELECT N'InvoiceItems',
       (SELECT COUNT(*) FROM AirlineAIS.dbo.InvoiceItems),
       (SELECT COUNT(*) FROM AirlineAIS_Reporting.dbo.InvoiceItems);
GO

-- 5.3 Просмотр данных на подписчике (представления отчётности UC-17)
SELECT id, flight_number, performed_at, planned_total, actual_total
FROM AirlineAIS_Reporting.dbo.v_ServiceOrders
ORDER BY id;

SELECT invoice_number, expected_total, billed_total, diff_total, status
FROM AirlineAIS_Reporting.dbo.v_Invoices
ORDER BY invoice_number;
GO
