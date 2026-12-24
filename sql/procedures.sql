-- Хранимые процедуры АИС авиакомпании (14 процедур).
-- Транзакции с проверками бизнес-правил выполняются на стороне SQL Server.

DROP PROCEDURE IF EXISTS dbo.CreateMaintenance, dbo.CompleteMaintenance;
GO

-- ============================================================
-- 1. Блокировка расписания и пересчёт состояния ВС
-- ============================================================

-- Исключительная блокировка расписания до конца транзакции вызывающей процедуры.
CREATE OR ALTER PROCEDURE dbo.LockSchedule
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @result int;
    EXEC @result = sys.sp_getapplock
        @Resource = N'AirlineAIS:Schedule', @LockMode = N'Exclusive',
        @LockOwner = N'Transaction', @LockTimeout = 5000, @DbPrincipal = N'public';
    IF @result < 0 THROW 51004, N'Расписание занято другой операцией. Повторите запрос.', 1;
END;
GO

-- Пересчёт технического состояния ВС на основании открытых критических неисправностей.
CREATE OR ALTER PROCEDURE dbo.RecalculateAircraftStatus
    @aircraft_id int
AS
BEGIN
    SET NOCOUNT ON;
    IF @@TRANCOUNT = 0
        THROW 51005, N'Пересчёт статуса требует транзакции вызывающей процедуры.', 1;

    DECLARE @status nvarchar(50);
    SELECT @status = status FROM dbo.Aircrafts WHERE id = @aircraft_id;
    IF @status IS NULL THROW 51001, N'Воздушное судно не найдено.', 1;

    IF @status <> N'Списан'
    BEGIN
        SET @status = CASE
            WHEN EXISTS (SELECT 1 FROM dbo.Malfunctions WHERE aircraft_id = @aircraft_id AND status = N'Открыта' AND severity = N'Критическая')
                THEN N'Неисправен'
            ELSE N'Готов к вылету'
        END;
        UPDATE dbo.Aircrafts SET status = @status WHERE id = @aircraft_id;
        IF @status = N'Неисправен'
            UPDATE dbo.Flights
            SET needs_aircraft_replacement = 1,
                preflight_check_id = NULL,
                ground_service_completed = 0,
                ground_service_completed_at = NULL,
                ground_service_completed_by = NULL
            WHERE aircraft_id = @aircraft_id AND status = N'Запланирован';
    END;
END;
GO

-- ============================================================
-- 2. Рейсы, назначения ВС и экипажа, готовность НО
-- ============================================================

-- Назначение или замена самолёта на рейс.
CREATE OR ALTER PROCEDURE dbo.AssignAircraft
    @flight_id int, @aircraft_id int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRANSACTION;
    EXEC dbo.LockSchedule;

    DECLARE @status nvarchar(50), @old_aircraft_id int, @preflight_passed bit, @dep_time datetime2;
    SELECT @status = f.status, @old_aircraft_id = f.aircraft_id, @dep_time = f.scheduled_departure,
           @preflight_passed = COALESCE(pc.is_passed, CAST(0 AS BIT))
    FROM dbo.Flights f
    LEFT JOIN dbo.PreflightChecks pc ON pc.id = f.preflight_check_id
    WHERE f.id = @flight_id;
    IF @status IS NULL THROW 51001, N'Рейс не найден.', 1;

    DECLARE @type_ok bit, @ready bit, @busy bit;
    SELECT @type_ok = type_ok, @ready = ready, @busy = busy
    FROM dbo.fn_AircraftAvailability(@flight_id, NULL, NULL) WHERE id = @aircraft_id;

    IF @type_ok IS NULL THROW 51001, N'Воздушное судно не найдено.', 1;
    IF @status <> N'Запланирован' THROW 51002, N'BR-8: Назначение доступно только для запланированных рейсов.', 1;
    IF @type_ok = 0 THROW 51002, N'BR-3: Тип ВС не соответствует рейсу.', 1;
    IF @ready = 0 THROW 51002, N'BR-3: Назначить можно только самолёт в статусе «Готов к вылету».', 1;
    IF @busy = 1 THROW 51002, N'BR-4: Борт занят с учетом часового интервала.', 1;

    IF @old_aircraft_id <> @aircraft_id
    BEGIN
        IF @preflight_passed = 1
            THROW 51002, N'После прохождения предполётного осмотра обычная замена самолёта запрещена.', 1;
        IF EXISTS (SELECT 1 FROM dbo.Flights WHERE id = @flight_id AND ground_service_completed = 1)
            THROW 51002, N'Перед заменой самолёта снимите подтверждение готовности рейса.', 1;
        IF EXISTS (SELECT 1 FROM dbo.ServiceOrders WHERE flight_id = @flight_id AND status = N'Оформлена')
            THROW 51002, N'Перед заменой самолёта завершите или отмените открытые заявки на наземное обслуживание рейса.', 1;
    END

    UPDATE dbo.Flights
    SET aircraft_id = @aircraft_id,
        needs_aircraft_replacement = 0,
        preflight_check_id = CASE WHEN aircraft_id = @aircraft_id THEN preflight_check_id ELSE NULL END
    WHERE id = @flight_id;

    -- Если борт назначен на более ранний рейс, сбрасываем осмотры и готовность его более поздних запланированных рейсов.
    UPDATE dbo.Flights
    SET preflight_check_id = NULL,
        ground_service_completed = 0,
        ground_service_completed_at = NULL,
        ground_service_completed_by = NULL
    WHERE aircraft_id = @aircraft_id AND id <> @flight_id AND status = N'Запланирован'
      AND (scheduled_departure > @dep_time OR (scheduled_departure = @dep_time AND id > @flight_id))
      AND (preflight_check_id IS NOT NULL OR ground_service_completed = 1);
    COMMIT TRANSACTION;
END;
GO

-- Назначение состава экипажа на рейс (допуски пилотов, 12-часовой отдых, норматив).
CREATE OR ALTER PROCEDURE dbo.AssignCrew
    @flight_id int, @crew_ids_json nvarchar(max)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRANSACTION;
    EXEC dbo.LockSchedule;

    DECLARE @status nvarchar(50), @pilots_req int, @attendants_req int;
    SELECT @status = status, @pilots_req = pilots_required, @attendants_req = attendants_required
    FROM dbo.v_FlightRoutes WHERE id = @flight_id;

    IF @status IS NULL THROW 51001, N'Рейс не найден.', 1;
    IF @status <> N'Запланирован' THROW 51002, N'BR-8: Назначение доступно только для запланированных рейсов.', 1;

    DECLARE @selected table(id int PRIMARY KEY);
    INSERT @selected(id) SELECT DISTINCT CONVERT(int, [value]) FROM OPENJSON(@crew_ids_json);
    IF NOT EXISTS (SELECT 1 FROM @selected) THROW 51002, N'Список экипажа не может быть пустым.', 1;

    DECLARE @crew table(id int PRIMARY KEY, position nvarchar(50), qualified bit, busy bit);
    INSERT @crew
    SELECT c.id, c.position, c.qualified, c.busy
    FROM @selected s JOIN dbo.fn_CrewAvailability(@flight_id, NULL, NULL) c ON c.id = s.id;

    DECLARE @total int, @pilots int, @attendants int;
    SELECT @total = COUNT(*),
           @pilots = SUM(CASE WHEN position = N'Пилот' THEN 1 ELSE 0 END),
           @attendants = SUM(CASE WHEN position = N'Бортпроводник' THEN 1 ELSE 0 END)
    FROM @crew;

    IF @total <> (SELECT COUNT(*) FROM @selected) THROW 51002, N'BR-5: Один из сотрудников не найден.', 1;
    IF EXISTS (SELECT 1 FROM @crew WHERE qualified = 0) THROW 51002, N'BR-5: У пилота нет допуска к этому типу ВС.', 1;
    IF EXISTS (SELECT 1 FROM @crew WHERE busy = 1) THROW 51002, N'BR-6: Нарушен 12-часовой отдых.', 1;
    IF @pilots < @pilots_req OR @attendants < @attendants_req THROW 51002, N'BR-5: Неполный экипаж по нормативу.', 1;

    DELETE FROM dbo.FlightCrewAssignments WHERE flight_id = @flight_id;
    INSERT dbo.FlightCrewAssignments (flight_id, crew_member_id) SELECT @flight_id, id FROM @crew;
    COMMIT TRANSACTION;
END;
GO

-- Смена статуса рейса (с регистрацией фактического времени) или перенос расписания.
CREATE OR ALTER PROCEDURE dbo.UpdateFlight
    @flight_id int, @status nvarchar(50) = NULL,
    @scheduled_departure datetime2 = NULL, @scheduled_arrival datetime2 = NULL,
    @reason nvarchar(255) = NULL,
    @actual_departure datetime2 = NULL, @actual_arrival datetime2 = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRANSACTION;
    EXEC dbo.LockSchedule;

    DECLARE @current nvarchar(50), @aircraft_id int, @dep_airport_id int, @arr_airport_id int;
    DECLARE @ground_completed bit, @preflight_passed bit;
    DECLARE @old_dep datetime2, @old_arr datetime2, @old_actual_dep datetime2, @old_reason nvarchar(255);
    DECLARE @now_msk datetime2 = DATEADD(hour, 3, SYSUTCDATETIME());
    SELECT @current = f.status, @aircraft_id = f.aircraft_id,
           @dep_airport_id = f.departure_airport_id,
           @arr_airport_id = f.arrival_airport_id,
           @ground_completed = f.ground_service_completed,
           @preflight_passed = COALESCE(pc.is_passed, CAST(0 AS BIT)),
           @old_dep = f.scheduled_departure, @old_arr = f.scheduled_arrival,
           @old_actual_dep = f.actual_departure, @old_reason = f.change_reason
    FROM dbo.Flights f
    LEFT JOIN dbo.PreflightChecks pc ON pc.id = f.preflight_check_id
    WHERE f.id = @flight_id;

    IF @current IS NULL THROW 51001, N'Рейс не найден.', 1;
    IF @current IN (N'Отменен', N'Завершен')
        THROW 51002, N'BR-8: Нельзя редактировать завершенный или отмененный рейс.', 1;

    IF @status IS NOT NULL
    BEGIN
        IF @scheduled_departure IS NOT NULL OR @scheduled_arrival IS NOT NULL
            THROW 51002, N'Измените время и статус рейса отдельными запросами.', 1;
        IF @status NOT IN (N'Выполняется', N'Завершен', N'Отменен')
           OR (@current = N'Выполняется' AND @status <> N'Завершен')
           OR (@current = N'Запланирован' AND @status = N'Завершен')
            THROW 51002, N'Недопустимый переход между статусами рейса.', 1;

        IF @status = N'Выполняется'
        BEGIN
            IF @actual_departure IS NULL THROW 51002, N'Укажите фактическую дату и время вылета.', 1;
            IF @actual_arrival IS NOT NULL THROW 51002, N'Фактическое время прибытия указывается при завершении рейса.', 1;
            IF @actual_departure > @now_msk THROW 51002, N'Фактическое время вылета не может быть в будущем (МСК).', 1;

            IF @aircraft_id IS NULL THROW 51002, N'BR-3: Сначала назначьте самолет на рейс.', 1;
            IF EXISTS (SELECT 1 FROM dbo.Flights WHERE aircraft_id = @aircraft_id AND id <> @flight_id AND status = N'Выполняется')
                THROW 51002, N'Самолёт уже выполняет другой рейс.', 1;
            DECLARE @cur_airport_id int;
            SELECT @cur_airport_id = current_airport_id FROM dbo.Aircrafts WHERE id = @aircraft_id;
            IF @cur_airport_id IS NULL
                THROW 51002, N'Самолёт находится в полёте и не может выполнить вылет.', 1;
            IF @cur_airport_id <> @dep_airport_id
                THROW 51002, N'Текущее местоположение самолёта не совпадает с аэропортом отправления рейса.', 1;
            IF EXISTS (SELECT 1 FROM dbo.v_FlightRoutes WHERE id = @flight_id AND (needs_aircraft_replacement = 1 OR aircraft_status <> N'Готов к вылету'))
                THROW 51002, N'BR-3: Перед началом рейса требуется устранение неисправности или замена самолета.', 1;
            IF EXISTS (SELECT 1 FROM dbo.v_FlightRoutes WHERE id = @flight_id
                       AND (pilots < pilots_required OR attendants < attendants_required))
                THROW 51002, N'BR-5: Перед началом рейса назначьте полный экипаж.', 1;
            IF @preflight_passed = 0
                THROW 51002, N'Перед началом рейса необходимо пройти предполётный осмотр воздушного судна.', 1;
            IF EXISTS (SELECT 1 FROM dbo.fn_EarlierFlights(@aircraft_id, @flight_id, @old_dep))
                THROW 51002, N'Перед началом этого рейса необходимо выполнить, перенести или отменить более ранний запланированный рейс данного самолёта.', 1;
            IF @ground_completed = 0
                THROW 51002, N'Перед началом рейса необходимо подтвердить готовность наземного обслуживания.', 1;

            -- Местоположение ВС (NULL) обновляет триггер trg_Flights_StatusChanged.
            UPDATE dbo.Flights
            SET status = N'Выполняется',
                actual_departure = @actual_departure,
                change_reason = COALESCE(@reason, change_reason)
            WHERE id = @flight_id;

            -- Исключаем повторное использование ранее пройденных осмотров этого борта на других запланированных рейсах.
            UPDATE dbo.Flights
            SET preflight_check_id = NULL,
                ground_service_completed = 0,
                ground_service_completed_at = NULL,
                ground_service_completed_by = NULL
            WHERE aircraft_id = @aircraft_id AND id <> @flight_id AND status = N'Запланирован'
              AND (preflight_check_id IS NOT NULL OR ground_service_completed = 1);
        END
        ELSE IF @status = N'Завершен'
        BEGIN
            IF @actual_arrival IS NULL THROW 51002, N'Укажите фактическую дату и время прибытия.', 1;
            IF @actual_departure IS NOT NULL THROW 51002, N'Фактическое время вылета нельзя менять при завершении рейса.', 1;
            IF @actual_arrival > @now_msk THROW 51002, N'Фактическое время прибытия не может быть в будущем (МСК).', 1;
            IF @old_actual_dep IS NOT NULL AND @actual_arrival <= @old_actual_dep
                THROW 51002, N'Фактическое время прибытия должно быть позже фактического времени вылета.', 1;

            -- Местоположение ВС (аэропорт прибытия) обновляет триггер trg_Flights_StatusChanged.
            UPDATE dbo.Flights
            SET status = N'Завершен',
                actual_arrival = @actual_arrival,
                change_reason = COALESCE(@reason, change_reason)
            WHERE id = @flight_id;
        END
        ELSE IF @status = N'Отменен'
        BEGIN
            IF @actual_departure IS NOT NULL OR @actual_arrival IS NOT NULL
                THROW 51002, N'Для отменённого рейса фактическое время вылета и прибытия не указывается.', 1;
            IF EXISTS (SELECT 1 FROM dbo.ServiceOrders WHERE flight_id = @flight_id AND status = N'Оформлена')
                THROW 51002, N'Перед отменой рейса подтвердите выполнение или отмените все открытые заявки на наземное обслуживание.', 1;
            UPDATE dbo.Flights
            SET status = @status,
                change_reason = COALESCE(NULLIF(@reason, N''), N'Отменен специалистом'),
                ground_service_completed = 0, ground_service_completed_at = NULL, ground_service_completed_by = NULL
            WHERE id = @flight_id;
        END;
    END
    ELSE
    BEGIN
        IF @actual_departure IS NOT NULL OR @actual_arrival IS NOT NULL
            THROW 51002, N'Фактическое время указывается при регистрации вылета или прибытия.', 1;
        IF @current <> N'Запланирован' THROW 51002, N'BR-8: Нельзя менять расписание выполняющегося рейса.', 1;
        IF @scheduled_departure IS NULL OR @scheduled_arrival IS NULL THROW 51002, N'Укажите новое время вылета и прилета.', 1;
        IF @scheduled_departure = @old_dep AND @scheduled_arrival = @old_arr
           AND (@reason IS NULL OR @reason = COALESCE(@old_reason, N''))
            THROW 51002, N'Расписание и причина изменения остались прежними.', 1;
        IF @scheduled_arrival <= @scheduled_departure THROW 51002, N'BR-2: Время прилета должно быть позже времени вылета.', 1;

        DECLARE @busy bit;
        SELECT @busy = busy
        FROM dbo.fn_AircraftAvailability(@flight_id, @scheduled_departure, @scheduled_arrival)
        WHERE id = @aircraft_id;

        IF @busy = 1 THROW 51002, N'BR-4: Борт занят на новое время рейса.', 1;
        IF EXISTS (
            SELECT 1 FROM dbo.fn_CrewAvailability(@flight_id, @scheduled_departure, @scheduled_arrival) c
            JOIN dbo.FlightCrewAssignments a ON a.crew_member_id = c.id
            WHERE a.flight_id = @flight_id AND c.busy = 1
        ) THROW 51002, N'BR-6: На новом времени рейса нарушен отдых экипажа.', 1;

        -- При изменении даты вылета или прибытия требуем предварительно обработать оформленные заявки соответствующего аэропорта.
        DECLARE @dep_date_changed bit = CASE WHEN CAST(@scheduled_departure AS DATE) <> CAST(@old_dep AS DATE) THEN 1 ELSE 0 END;
        DECLARE @arr_date_changed bit = CASE WHEN CAST(@scheduled_arrival AS DATE) <> CAST(@old_arr AS DATE) THEN 1 ELSE 0 END;
        IF EXISTS (
            SELECT 1 FROM dbo.ServiceOrders so
            JOIN dbo.Contracts c ON c.id = so.contract_id
            WHERE so.flight_id = @flight_id AND so.status = N'Оформлена'
              AND ((@dep_date_changed = 1 AND c.airport_id = @dep_airport_id)
                OR (@arr_date_changed = 1 AND c.airport_id = @arr_airport_id))
        )
            THROW 51002, N'Нельзя изменить дату рейса, пока в соответствующем аэропорту есть заявки в статусе «Оформлена».', 1;

        -- При переносе рейса заявки сохраняются, подтверждение НО сбрасывается; при смене даты вылета или нарушении очерёдности сбрасывается и осмотр.
        DECLARE @not_earliest bit = CASE WHEN EXISTS (
            SELECT 1 FROM dbo.fn_EarlierFlights(@aircraft_id, @flight_id, @scheduled_departure)
        ) THEN 1 ELSE 0 END;
        UPDATE dbo.Flights
        SET scheduled_departure = @scheduled_departure, scheduled_arrival = @scheduled_arrival,
            change_reason = COALESCE(@reason, change_reason),
            ground_service_completed = 0, ground_service_completed_at = NULL, ground_service_completed_by = NULL,
            preflight_check_id = CASE WHEN @dep_date_changed = 1 OR @not_earliest = 1 THEN NULL ELSE preflight_check_id END
        WHERE id = @flight_id;

        IF @aircraft_id IS NOT NULL
            UPDATE dbo.Flights
            SET preflight_check_id = NULL,
                ground_service_completed = 0,
                ground_service_completed_at = NULL,
                ground_service_completed_by = NULL
            WHERE aircraft_id = @aircraft_id AND id <> @flight_id AND status = N'Запланирован'
              AND (scheduled_departure > @scheduled_departure OR (scheduled_departure = @scheduled_departure AND id > @flight_id))
              AND (preflight_check_id IS NOT NULL OR ground_service_completed = 1);
    END;
    COMMIT TRANSACTION;
END;
GO

-- Подтверждение или снятие подтверждения завершения наземного обслуживания рейса.
CREATE OR ALTER PROCEDURE dbo.ConfirmGroundService
    @flight_id int, @user_id int, @completed bit = 1
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRANSACTION;
    EXEC dbo.LockSchedule;

    DECLARE @status nvarchar(50), @aircraft_id int, @preflight_passed bit, @orders int, @pending int;
    SELECT @status = status, @aircraft_id = aircraft_id, @preflight_passed = preflight_check_passed,
           @orders = ground_orders_departure, @pending = ground_orders_departure_pending
    FROM dbo.v_FlightRoutes WHERE id = @flight_id;
    IF @status IS NULL THROW 51001, N'Рейс не найден.', 1;
    IF @status <> N'Запланирован'
        THROW 51002, N'Менять статус наземного обслуживания можно только для запланированного рейса.', 1;

    IF @completed = 1
    BEGIN
        IF @aircraft_id IS NULL
            THROW 51002, N'Нельзя подтвердить наземное обслуживание рейса без назначенного самолёта.', 1;
        IF @preflight_passed = 0
            THROW 51002, N'Перед подтверждением готовности наземного обслуживания необходимо пройти предполётный осмотр воздушного судна.', 1;
        IF @orders = 0
            THROW 51002, N'Нельзя подтвердить готовность: нет действующих заявок на наземное обслуживание текущего самолёта в аэропорту отправления.', 1;
        IF @pending > 0
            THROW 51002, N'Нельзя подтвердить готовность: не по всем заявкам текущего самолёта в аэропорту отправления подтверждено выполнение.', 1;

        UPDATE dbo.Flights
        SET ground_service_completed = 1,
            ground_service_completed_at = DATEADD(hour, 3, SYSUTCDATETIME()),
            ground_service_completed_by = @user_id
        WHERE id = @flight_id;
    END
    ELSE
        UPDATE dbo.Flights
        SET ground_service_completed = 0, ground_service_completed_at = NULL, ground_service_completed_by = NULL
        WHERE id = @flight_id;

    COMMIT TRANSACTION;
END;
GO

-- ============================================================
-- 3. Технический контроль: регистрация и устранение неисправностей
-- ============================================================

-- Регистрация неисправности и пересчёт статуса ВС.
CREATE OR ALTER PROCEDURE dbo.CreateMalfunction
    @aircraft_id int, @severity nvarchar(50), @description nvarchar(500),
    @new_id int = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRANSACTION;
    EXEC dbo.LockSchedule;

    IF NOT EXISTS (SELECT 1 FROM dbo.Aircrafts WHERE id = @aircraft_id AND status <> N'Списан')
        THROW 51001, N'Воздушное судно не найдено.', 1;

    INSERT dbo.Malfunctions (aircraft_id, severity, description, status)
    VALUES (@aircraft_id, @severity, @description, N'Открыта');
    SET @new_id = CONVERT(int, SCOPE_IDENTITY());
    IF @severity = N'Критическая'
        EXEC dbo.RecalculateAircraftStatus @aircraft_id;
    COMMIT TRANSACTION;
END;
GO

-- Подтверждение устранения неисправности на основании подтверждающих документов и пересчёт статуса ВС.
CREATE OR ALTER PROCEDURE dbo.ResolveMalfunction
    @malf_id int,
    @resolved_at datetime2,
    @resolution_description nvarchar(500),
    @resolution_doc_number nvarchar(50),
    @user_id int,
    @user_airport_id int = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRANSACTION;
    EXEC dbo.LockSchedule;

    DECLARE @aircraft_id int, @reported_at datetime2, @severity nvarchar(50),
            @status nvarchar(50), @ac_airport_id int;
    SELECT @aircraft_id = m.aircraft_id, @reported_at = m.reported_at,
           @severity = m.severity, @status = m.status,
           @ac_airport_id = a.current_airport_id
    FROM dbo.Malfunctions m
    JOIN dbo.Aircrafts a ON a.id = m.aircraft_id
    WHERE m.id = @malf_id;

    IF @aircraft_id IS NULL THROW 51001, N'Неисправность не найдена.', 1;
    IF @status <> N'Открыта' THROW 51002, N'Устранение этой неисправности уже подтверждено.', 1;

    IF @user_airport_id IS NOT NULL
    BEGIN
        IF @ac_airport_id IS NULL
            THROW 51002, N'Нельзя подтвердить устранение неисправности: самолёт находится в полёте.', 1;
        IF @ac_airport_id <> @user_airport_id
            THROW 51003, N'Подтверждать устранение неисправности можно только для самолётов, находящихся в вашем аэропорту.', 1;
    END;

    DECLARE @now_msk datetime2 = DATEADD(hour, 3, SYSUTCDATETIME());
    IF @resolved_at > @now_msk
        THROW 51002, N'Дата устранения не может быть в будущем (МСК).', 1;

    DECLARE @reported_min datetime2 = DATEADD(minute, DATEDIFF(minute, 0, @reported_at), 0);
    IF @resolved_at < @reported_min
        THROW 51002, N'Дата устранения не может быть раньше даты обнаружения неисправности.', 1;
    IF @resolved_at < @reported_at
        SET @resolved_at = @reported_at;

    UPDATE dbo.Malfunctions
    SET status = N'Устранена',
        resolved_at = @resolved_at,
        resolution_description = @resolution_description,
        resolution_doc_number = @resolution_doc_number,
        resolved_by = @user_id
    WHERE id = @malf_id;

    IF @severity = N'Критическая'
        EXEC dbo.RecalculateAircraftStatus @aircraft_id;
    COMMIT TRANSACTION;
END;
GO

-- ============================================================
-- 4. Договоры, заявки на наземное обслуживание, приёмка и счета
-- ============================================================

-- Создание договора и изменение до первой заявки или счёта.
CREATE OR ALTER PROCEDURE dbo.SaveContract
    @id int = NULL, @contract_number nvarchar(50), @contractor_id int, @airport_id int,
    @start_date date, @end_date date, @notes nvarchar(500) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @end_date < @start_date
        THROW 51002, N'Дата окончания договора не может быть раньше даты начала.', 1;

    BEGIN TRANSACTION;
    EXEC dbo.LockSchedule;

    IF NOT EXISTS (SELECT 1 FROM dbo.Contractors WHERE id = @contractor_id)
        THROW 51001, N'Исполнитель не найден.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.Airports WHERE id = @airport_id)
        THROW 51001, N'Аэропорт не найден.', 1;
    IF EXISTS (SELECT 1 FROM dbo.Contracts WHERE contract_number = @contract_number AND (@id IS NULL OR id <> @id))
        THROW 51002, N'Договор с таким номером уже зарегистрирован.', 1;

    -- Одновременно в одном аэропорту у одного исполнителя может действовать только один договор.
    IF EXISTS (
        SELECT 1 FROM dbo.Contracts c
        WHERE c.contractor_id = @contractor_id AND c.airport_id = @airport_id
          AND (@id IS NULL OR c.id <> @id)
          AND c.start_date <= @end_date AND c.end_date >= @start_date
    )
        THROW 51002, N'Для выбранного исполнителя и аэропорта уже существует договор с пересекающимся сроком действия.', 1;

    IF @id IS NULL
    BEGIN
        INSERT dbo.Contracts (contract_number, contractor_id, airport_id, start_date, end_date, notes)
        VALUES (@contract_number, @contractor_id, @airport_id, @start_date, @end_date, @notes);
    END
    ELSE
    BEGIN
        DECLARE @can_edit bit;
        SELECT @can_edit = can_edit_or_delete FROM dbo.v_Contracts WHERE id = @id;
        IF @can_edit IS NULL THROW 51001, N'Договор не найден.', 1;
        IF @can_edit = 0 THROW 51002, N'После первой заявки или счёта изменить договор нельзя.', 1;

        UPDATE dbo.Contracts
        SET contract_number = @contract_number, contractor_id = @contractor_id,
            airport_id = @airport_id, start_date = @start_date, end_date = @end_date, notes = @notes
        WHERE id = @id;
    END;

    COMMIT TRANSACTION;
END;
GO

-- Оформление заявки на наземное обслуживание рейса по одному договору.
CREATE OR ALTER PROCEDURE dbo.CreateServiceOrder
    @flight_id int, @contract_id int, @planned_date date,
    @notes nvarchar(500) = NULL, @items_json nvarchar(max), @user_id int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;


    BEGIN TRANSACTION;
    EXEC dbo.LockSchedule;

    DECLARE @fl_status nvarchar(50), @ground_ready bit, @aircraft_id int, @departure int, @arrival int, @airport_id int;
    SELECT @fl_status = status, @ground_ready = ground_service_completed, @aircraft_id = aircraft_id,
           @departure = departure_airport_id, @arrival = arrival_airport_id
    FROM dbo.Flights WHERE id = @flight_id;

    IF @fl_status IS NULL THROW 51001, N'Рейс не найден.', 1;
    IF @fl_status NOT IN (N'Запланирован', N'Выполняется')
        THROW 51002, N'Нельзя создать заявку для завершённого или отменённого рейса.', 1;
    IF @aircraft_id IS NULL THROW 51002, N'Перед оформлением заявки назначьте самолёт на рейс.', 1;

    SELECT @airport_id = airport_id FROM dbo.Contracts WHERE id = @contract_id;
    IF @airport_id IS NULL OR @airport_id NOT IN (@departure, @arrival)
        THROW 51002, N'Аэропорт договора не входит в маршрут рейса.', 1;
    IF @airport_id = @departure AND @fl_status <> N'Запланирован'
        THROW 51002, N'После вылета можно заказать услуги только в аэропорту прибытия.', 1;
    IF @airport_id = @departure AND @ground_ready = 1
        THROW 51002, N'Перед заказом услуг в аэропорту вылета снимите подтверждение готовности рейса.', 1;

    -- Проверяем срок действия договора.
    IF NOT EXISTS (
        SELECT 1 FROM dbo.Contracts c
        WHERE c.id = @contract_id AND @planned_date BETWEEN c.start_date AND c.end_date
    )
        THROW 51002, N'Выбранный договор не действует в аэропорту обслуживания на указанную дату.', 1;

    DECLARE @items TABLE (service_id int NOT NULL, ordered_qty decimal(10,3) NOT NULL);
    INSERT @items (service_id, ordered_qty)
    SELECT service_id, ordered_qty
    FROM OPENJSON(@items_json) WITH (service_id int '$.service_id', ordered_qty decimal(10,3) '$.ordered_qty');

    IF NOT EXISTS (SELECT 1 FROM @items) THROW 51002, N'Добавьте хотя бы одну услугу в заявку.', 1;
    IF EXISTS (SELECT 1 FROM @items GROUP BY service_id HAVING COUNT(*) > 1)
        THROW 51002, N'Услуги в заявке не должны повторяться.', 1;

    -- Проверяем наличие фиксированного тарифа в договоре.
    IF EXISTS (
        SELECT 1 FROM @items i
        LEFT JOIN dbo.ContractServices cs ON cs.contract_id = @contract_id AND cs.service_id = i.service_id
        WHERE cs.id IS NULL
    )
        THROW 51002, N'Одна из услуг не предусмотрена выбранным договором.', 1;

    INSERT dbo.ServiceOrders (flight_id, aircraft_id, contract_id, planned_date, status, created_by, notes)
    VALUES (@flight_id, @aircraft_id, @contract_id, @planned_date, N'Оформлена', @user_id, @notes);

    DECLARE @new_id int = CONVERT(int, SCOPE_IDENTITY());

    INSERT dbo.ServiceOrderItems (order_id, contract_service_id, ordered_qty)
    SELECT @new_id, cs.id, i.ordered_qty
    FROM @items i
    JOIN dbo.ContractServices cs ON cs.contract_id = @contract_id AND cs.service_id = i.service_id;

    COMMIT TRANSACTION;
    SELECT @new_id AS id, N'НО-' + CONVERT(nvarchar(10), @new_id) AS order_number;
END;
GO

-- Документальная приёмка наземных услуг и завершение заявки.
CREATE OR ALTER PROCEDURE dbo.AcceptServiceOrder
    @order_id int, @acceptance_doc_number nvarchar(50),
    @items_json nvarchar(max), @user_id int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRANSACTION;
    EXEC dbo.LockSchedule;

    DECLARE @status nvarchar(20), @contract_id int, @performed_date date;
    SELECT @status = status, @contract_id = contract_id, @performed_date = CAST(performed_at AS date)
    FROM dbo.ServiceOrders WHERE id = @order_id;

    IF @status IS NULL THROW 51001, N'Заявка не найдена.', 1;
    IF @status <> N'Выполнена'
        THROW 51002, N'Документальная приёмка заявки возможна только в статусе «Выполнена».', 1;

    IF EXISTS (SELECT 1 FROM dbo.v_ServiceOrders
               WHERE id = @order_id AND is_arrival = 1 AND flight_status <> N'Завершен')
        THROW 51002, N'Услуги в аэропорту прибытия можно принять после завершения рейса.', 1;

    IF NOT EXISTS (SELECT 1 FROM dbo.Contracts WHERE id = @contract_id AND @performed_date BETWEEN start_date AND end_date)
        THROW 51002, N'Фактическая дата оказания услуг выходит за срок действия договора.', 1;

    IF EXISTS (SELECT 1 FROM dbo.Invoices WHERE contract_id = @contract_id AND status = N'Согласован'
                 AND @performed_date BETWEEN period_start AND period_end)
        THROW 51002, N'По этому договору уже согласован счёт за период, включающий фактическую дату услуг.', 1;

    DECLARE @input TABLE (
        item_id int NULL, actual_qty decimal(10,3) NOT NULL,
        discrepancy_reason nvarchar(300) NULL
    );
    INSERT @input (item_id, actual_qty, discrepancy_reason)
    SELECT item_id, actual_qty, NULLIF(LTRIM(RTRIM(discrepancy_reason)), N'')
    FROM OPENJSON(@items_json) WITH (
        item_id int '$.item_id', actual_qty decimal(10,3) '$.actual_qty',
        discrepancy_reason nvarchar(300) '$.discrepancy_reason'
    );

    IF EXISTS (SELECT 1 FROM @input WHERE item_id IS NULL)
        THROW 51002, N'Передайте идентификатор каждой позиции заявки.', 1;
    IF EXISTS (SELECT 1 FROM @input GROUP BY item_id HAVING COUNT(*) > 1)
        THROW 51002, N'Позиция заявки не может быть передана дважды.', 1;
    IF EXISTS (SELECT 1 FROM @input i
                 WHERE NOT EXISTS (SELECT 1 FROM dbo.ServiceOrderItems soi WHERE soi.id = i.item_id AND soi.order_id = @order_id))
        THROW 51001, N'Указана позиция, не принадлежащая данной заявке.', 1;
    IF EXISTS (SELECT 1 FROM dbo.ServiceOrderItems soi WHERE soi.order_id = @order_id
                 AND NOT EXISTS (SELECT 1 FROM @input i WHERE i.item_id = soi.id))
        THROW 51002, N'Укажите фактический объём для каждой заказанной услуги (0 — если не выполнена).', 1;

    IF EXISTS (SELECT 1 FROM @input i JOIN dbo.ServiceOrderItems soi ON soi.id = i.item_id
               WHERE i.actual_qty <> soi.ordered_qty AND i.discrepancy_reason IS NULL)
        THROW 51002, N'При отличии фактического объёма от заказанного укажите причину расхождения.', 1;

    UPDATE soi
    SET soi.actual_qty = i.actual_qty,
        soi.discrepancy_reason = i.discrepancy_reason
    FROM dbo.ServiceOrderItems soi
    JOIN @input i ON i.item_id = soi.id;

    UPDATE dbo.ServiceOrders
    SET status = N'Завершена',
        acceptance_doc_number = @acceptance_doc_number,
        accepted_at = DATEADD(hour, 3, SYSUTCDATETIME()),
        accepted_by = @user_id
    WHERE id = @order_id;

    COMMIT TRANSACTION;
END;
GO

-- Корректировка фактически принятого объёма существующей позиции завершённой заявки (до согласования счёта).
CREATE OR ALTER PROCEDURE dbo.CorrectOrderAcceptance
    @order_id int, @item_id int, @actual_qty decimal(10,3),
    @correction_reason nvarchar(300), @user_id int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRANSACTION;
    EXEC dbo.LockSchedule;

    DECLARE @status nvarchar(20), @contract_id int, @performed_date date;
    SELECT @status = status, @contract_id = contract_id, @performed_date = CAST(performed_at AS date)
    FROM dbo.ServiceOrders WHERE id = @order_id;

    IF @status IS NULL THROW 51001, N'Заявка не найдена.', 1;
    IF @status <> N'Завершена' THROW 51002, N'Корректировка доступна только для завершённых заявок.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.ServiceOrderItems WHERE id = @item_id AND order_id = @order_id)
        THROW 51001, N'Позиция заявки не найдена.', 1;

    IF EXISTS (
        SELECT 1 FROM dbo.Invoices
        WHERE contract_id = @contract_id AND status = N'Согласован'
          AND @performed_date BETWEEN period_start AND period_end
    )
        THROW 51002, N'Корректировка запрещена: по договору за этот период уже согласован счёт.', 1;

    UPDATE dbo.ServiceOrderItems
    SET actual_qty = @actual_qty,
        discrepancy_reason = CASE WHEN @actual_qty <> ordered_qty AND discrepancy_reason IS NULL
                                  THEN @correction_reason ELSE discrepancy_reason END,
        correction_reason = @correction_reason,
        corrected_by = @user_id,
        corrected_at = DATEADD(hour, 3, SYSUTCDATETIME())
    WHERE id = @item_id;

    COMMIT TRANSACTION;
END;
GO

-- Регистрация входящего счёта по договору за расчётный период.
CREATE OR ALTER PROCEDURE dbo.CreateInvoice
    @invoice_number nvarchar(50), @invoice_date date, @contract_id int,
    @period_start date, @period_end date, @notes nvarchar(500) = NULL,
    @items_json nvarchar(max), @user_id int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @period_end < @period_start
        THROW 51002, N'Дата окончания расчётного периода не может быть раньше даты начала.', 1;

    BEGIN TRANSACTION;
    EXEC dbo.LockSchedule;

    IF NOT EXISTS (SELECT 1 FROM dbo.Contracts WHERE id = @contract_id)
        THROW 51001, N'Договор не найден.', 1;

    -- Активные счета одного договора не должны пересекаться по периоду (отклонённые не мешают).
    IF EXISTS (
        SELECT 1 FROM dbo.Invoices
        WHERE contract_id = @contract_id AND status IN (N'На проверке', N'Согласован')
          AND period_start <= @period_end AND period_end >= @period_start
    )
        THROW 51002, N'По этому договору уже существует активный счёт с пересекающимся расчётным периодом.', 1;

    IF EXISTS (
        SELECT 1 FROM dbo.Invoices
        WHERE contract_id = @contract_id AND status IN (N'На проверке', N'Согласован')
          AND invoice_number = @invoice_number
    )
        THROW 51002, N'Активный счёт с таким номером по данному договору уже зарегистрирован.', 1;

    DECLARE @items TABLE (
        service_id int, billed_qty decimal(10,3), billed_price decimal(12,2)
    );
    INSERT @items (service_id, billed_qty, billed_price)
    SELECT service_id, billed_qty, billed_price
    FROM OPENJSON(@items_json) WITH (
        service_id int '$.service_id', billed_qty decimal(10,3) '$.billed_qty', billed_price decimal(12,2) '$.billed_price'
    );

    IF NOT EXISTS (SELECT 1 FROM @items) THROW 51002, N'Добавьте хотя бы одну позицию счёта.', 1;
    IF EXISTS (SELECT 1 FROM @items GROUP BY service_id HAVING COUNT(*) > 1)
        THROW 51002, N'Одна и та же услуга не должна повторяться в счёте.', 1;
    IF EXISTS (SELECT 1 FROM @items i WHERE NOT EXISTS (SELECT 1 FROM dbo.Services s WHERE s.id = i.service_id))
        THROW 51001, N'Одна из указанных в счёте услуг не найдена в справочнике.', 1;

    INSERT dbo.Invoices (invoice_number, invoice_date, contract_id, period_start, period_end, status, created_by, notes)
    VALUES (@invoice_number, @invoice_date, @contract_id, @period_start, @period_end, N'На проверке', @user_id, @notes);

    DECLARE @new_id int = CONVERT(int, SCOPE_IDENTITY());

    INSERT dbo.InvoiceItems (invoice_id, service_id, billed_qty, billed_price)
    SELECT @new_id, service_id, billed_qty, billed_price FROM @items;

    COMMIT TRANSACTION;
    SELECT @new_id AS id;
END;
GO

-- Принятие решения по счёту: согласование (только без расхождений) или отклонение с причиной.
CREATE OR ALTER PROCEDURE dbo.ReviewInvoice
    @invoice_id int, @decision nvarchar(20), @rejection_reason nvarchar(500) = NULL, @user_id int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRANSACTION;
    EXEC dbo.LockSchedule;

    DECLARE @status nvarchar(20);
    SELECT @status = status FROM dbo.Invoices WHERE id = @invoice_id;
    IF @status IS NULL THROW 51001, N'Счёт не найден.', 1;
    IF @status <> N'На проверке'
        THROW 51002, N'Решение можно принять только для счёта в статусе «На проверке».', 1;

    IF @decision = N'Согласован'
    BEGIN
        IF EXISTS (
            SELECT 1
            FROM dbo.ServiceOrders o
            JOIN dbo.Invoices i ON i.contract_id = o.contract_id
            WHERE i.id = @invoice_id
              AND o.status IN (N'Оформлена', N'Выполнена')
              AND o.planned_date BETWEEN i.period_start AND i.period_end
        )
            THROW 51002, N'Нельзя согласовать счёт: за расчётный период по данному договору имеются незакрытые заявки.', 1;
        DECLARE @rows int, @differences int;
        SELECT @rows = COUNT(*), @differences = COUNT(CASE WHEN match_status <> N'Совпадает' THEN 1 END)
        FROM dbo.fn_ReconcileInvoice(@invoice_id);
        IF @rows = 0
            THROW 51002, N'Нельзя согласовать пустой счёт.', 1;
        IF @differences > 0
            THROW 51002, N'Нельзя согласовать счёт: обнаружены расхождения по позициям. Отклоните счёт или дождитесь корректировки приёмки.', 1;

        UPDATE dbo.Invoices
        SET status = N'Согласован', reviewed_by = @user_id,
            reviewed_at = DATEADD(hour, 3, SYSUTCDATETIME()), rejection_reason = NULL
        WHERE id = @invoice_id;
    END
    ELSE IF @decision = N'Отклонён'
    BEGIN
        IF @rejection_reason IS NULL OR LEN(LTRIM(RTRIM(@rejection_reason))) = 0
            THROW 51002, N'При отклонении счёта обязательно укажите причину.', 1;

        UPDATE dbo.Invoices
        SET status = N'Отклонён', reviewed_by = @user_id,
            reviewed_at = DATEADD(hour, 3, SYSUTCDATETIME()),
            rejection_reason = LTRIM(RTRIM(@rejection_reason))
        WHERE id = @invoice_id;
    END;

    COMMIT TRANSACTION;
END;
GO
