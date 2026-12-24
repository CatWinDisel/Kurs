-- 3.1 Активация публикации
USE AirlineAIS;
GO

EXEC sp_changepublication
    @publication = N'AirlineAIS_Reports',
    @property = N'status',
    @value = N'active';
GO

-- 3.2 Создание PUSH-подписки
DECLARE @server sysname = @@SERVERNAME;

EXEC sp_addsubscription
    @publication = N'AirlineAIS_Reports',
    @subscriber = @server,
    @destination_db = N'AirlineAIS_Reporting',
    @subscription_type = N'push',
    @update_mode = N'read only';
GO

-- 3.3 Запуск первоначальной синхронизации
EXEC sp_startpublication_snapshot
    @publication = N'AirlineAIS_Reports';
GO
