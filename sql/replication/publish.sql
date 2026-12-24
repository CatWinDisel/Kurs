-- 1.1 Создание базы данных подписчика
USE master;
GO

IF DB_ID(N'AirlineAIS_Reporting') IS NULL
    CREATE DATABASE AirlineAIS_Reporting;
GO

-- 1.2 Настройка распространителя и регистрация издателя (если ещё не настроены)
IF NOT EXISTS (SELECT 1 FROM sys.databases WHERE is_distributor = 1)
BEGIN
    DECLARE @srv sysname = @@SERVERNAME;
    EXEC sp_adddistributor
        @distributor = @srv;
    EXEC sp_adddistributiondb
        @database = N'distribution';
    EXEC sp_adddistpublisher
        @publisher = @srv,
        @distribution_db = N'distribution';
END;
GO

-- 1.3 Разрешение публикации и подписки
USE master;
GO

EXEC sp_replicationdboption
    @dbname = N'AirlineAIS',
    @optname = N'publish',
    @value = N'true';
GO

EXEC sp_replicationdboption
    @dbname = N'AirlineAIS_Reporting',
    @optname = N'subscribe',
    @value = N'true';
GO

-- 1.4 Создание публикации транзакций
USE AirlineAIS;
GO

EXEC sp_addpublication
    @publication = N'AirlineAIS_Reports',
    @repl_freq = N'continuous';
GO

-- 1.5 Создание агента моментального снимка
USE AirlineAIS;
GO

EXEC sp_addpublication_snapshot
    @publication = N'AirlineAIS_Reports',
    @frequency_type = 1;
GO
