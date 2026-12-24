-- Только для новой пустой БД. Запуск через setup_laptop.py (install.cmd).
IF DB_ID() <= 4 OR EXISTS (SELECT 1 FROM sys.tables WHERE is_ms_shipped = 0)
    THROW 51099, N'Для установки нужна новая пустая база данных.', 1;

-- 1. Роли
CREATE TABLE Roles (
    id INT IDENTITY(1,1) PRIMARY KEY,
    name NVARCHAR(100) NOT NULL UNIQUE,
    code VARCHAR(20) NOT NULL UNIQUE
);

-- 2. Аэропорты
CREATE TABLE Airports (
    id INT IDENTITY(1,1) PRIMARY KEY,
    iata_code CHAR(3) NOT NULL UNIQUE,
    name NVARCHAR(100) NOT NULL,
    city NVARCHAR(100) NOT NULL
);

-- 3. Пользователи
CREATE TABLE Users (
    id INT IDENTITY(1,1) PRIMARY KEY,
    login NVARCHAR(50) NOT NULL UNIQUE,
    [password] NVARCHAR(255) NOT NULL,
    full_name NVARCHAR(150) NOT NULL,
    role_id INT NOT NULL REFERENCES Roles(id),
    airport_id INT NULL REFERENCES Airports(id)
);

-- 4. Типы воздушных судов (с нормативами экипажа)
CREATE TABLE AircraftTypes (
    id INT IDENTITY(1,1) PRIMARY KEY,
    name NVARCHAR(100) NOT NULL UNIQUE,
    passenger_capacity INT NOT NULL CHECK (passenger_capacity > 0),
    required_pilots INT NOT NULL CHECK (required_pilots > 0),
    required_attendants INT NOT NULL CHECK (required_attendants > 0)
);

-- 5. Воздушные суда
CREATE TABLE Aircrafts (
    id INT IDENTITY(1,1) PRIMARY KEY,
    tail_number NVARCHAR(20) NOT NULL UNIQUE,
    aircraft_type_id INT NOT NULL REFERENCES AircraftTypes(id),
    current_airport_id INT NULL REFERENCES Airports(id),
    status NVARCHAR(50) NOT NULL DEFAULT N'Готов к вылету'
        CONSTRAINT CK_Aircrafts_Status CHECK (status IN (N'Готов к вылету', N'Неисправен', N'Списан'))
);

-- 6. Сотрудники экипажа
CREATE TABLE CrewMembers (
    id INT IDENTITY(1,1) PRIMARY KEY,
    full_name NVARCHAR(150) NOT NULL,
    position NVARCHAR(50) NOT NULL CHECK (position IN (N'Пилот', N'Бортпроводник'))
);

-- 7. Допуски пилотов к типам ВС (M:N)
CREATE TABLE CrewQualifications (
    crew_member_id INT NOT NULL REFERENCES CrewMembers(id) ON DELETE CASCADE,
    aircraft_type_id INT NOT NULL REFERENCES AircraftTypes(id) ON DELETE CASCADE,
    PRIMARY KEY (crew_member_id, aircraft_type_id)
);

-- 8. Рейсы
CREATE TABLE Flights (
    id INT IDENTITY(1,1) PRIMARY KEY,
    flight_number NVARCHAR(20) NOT NULL,
    departure_airport_id INT NOT NULL REFERENCES Airports(id),
    arrival_airport_id INT NOT NULL REFERENCES Airports(id),
    aircraft_type_id INT NOT NULL REFERENCES AircraftTypes(id),
    aircraft_id INT NULL REFERENCES Aircrafts(id),
    scheduled_departure DATETIME2 NOT NULL,
    scheduled_arrival DATETIME2 NOT NULL,
    status NVARCHAR(50) NOT NULL DEFAULT N'Запланирован'
        CHECK (status IN (N'Запланирован', N'Выполняется', N'Завершен', N'Отменен')),
    change_reason NVARCHAR(255) NULL,
    needs_aircraft_replacement BIT NOT NULL DEFAULT 0,
    ground_service_completed BIT NOT NULL DEFAULT 0,
    ground_service_completed_at DATETIME2 NULL,
    ground_service_completed_by INT NULL REFERENCES Users(id),
    actual_departure DATETIME2 NULL,
    actual_arrival DATETIME2 NULL,
    preflight_check_id INT NULL,
    CONSTRAINT CK_Flights_Airports CHECK (departure_airport_id <> arrival_airport_id),
    CONSTRAINT CK_Flights_Times CHECK (scheduled_arrival > scheduled_departure),
    CONSTRAINT CK_Flights_ActualTimes CHECK (actual_arrival IS NULL OR actual_departure IS NULL OR actual_arrival > actual_departure),
    CONSTRAINT CK_Flights_PreflightAircraft CHECK (preflight_check_id IS NULL OR aircraft_id IS NOT NULL)
);

-- 9. Предполётные осмотры воздушных судов
CREATE TABLE PreflightChecks (
    id INT IDENTITY(1,1) PRIMARY KEY,
    flight_id INT NOT NULL REFERENCES Flights(id),
    aircraft_id INT NOT NULL REFERENCES Aircrafts(id),
    checked_by INT NOT NULL REFERENCES Users(id),
    checked_at DATETIME2 NOT NULL DEFAULT DATEADD(hour, 3, SYSUTCDATETIME()),
    fuselage_ok BIT NOT NULL,
    wings_ok BIT NOT NULL,
    landing_gear_ok BIT NOT NULL,
    engines_ok BIT NOT NULL,
    hydraulics_ok BIT NOT NULL,
    lighting_ok BIT NOT NULL,
    is_passed BIT NOT NULL,
    malfunction_id INT NULL,
    comment NVARCHAR(500) NULL,
    CONSTRAINT UQ_PreflightChecks_FlightAircraft UNIQUE (id, flight_id, aircraft_id),
    CONSTRAINT CK_PreflightChecks_Result CHECK (
        (
            fuselage_ok = 1 AND wings_ok = 1 AND landing_gear_ok = 1
            AND engines_ok = 1 AND hydraulics_ok = 1 AND lighting_ok = 1
            AND is_passed = 1 AND malfunction_id IS NULL
        )
        OR (
            NOT (fuselage_ok = 1 AND wings_ok = 1 AND landing_gear_ok = 1
                 AND engines_ok = 1 AND hydraulics_ok = 1 AND lighting_ok = 1)
            AND comment IS NOT NULL AND LEN(LTRIM(RTRIM(comment))) > 0
        )
    )
);

ALTER TABLE Flights ADD CONSTRAINT FK_Flights_PreflightCheck
    FOREIGN KEY (preflight_check_id, id, aircraft_id)
    REFERENCES PreflightChecks(id, flight_id, aircraft_id);

-- 10. Назначения экипажа на рейсы (M:N)
CREATE TABLE FlightCrewAssignments (
    flight_id INT NOT NULL REFERENCES Flights(id) ON DELETE CASCADE,
    crew_member_id INT NOT NULL REFERENCES CrewMembers(id),
    PRIMARY KEY (flight_id, crew_member_id)
);

-- 11. Журнал неисправностей
CREATE TABLE Malfunctions (
    id INT IDENTITY(1,1) PRIMARY KEY,
    aircraft_id INT NOT NULL REFERENCES Aircrafts(id),
    reported_at DATETIME2 NOT NULL DEFAULT DATEADD(hour, 3, SYSUTCDATETIME()),
    description NVARCHAR(500) NOT NULL,
    severity NVARCHAR(50) NOT NULL CONSTRAINT CK_Malfunctions_Severity CHECK (severity IN (N'Критическая', N'Некритическая')),
    status NVARCHAR(50) NOT NULL DEFAULT N'Открыта' CHECK (status IN (N'Открыта', N'Устранена')),
    resolved_at DATETIME2 NULL,
    resolution_description NVARCHAR(500) NULL,
    resolution_doc_number NVARCHAR(50) NULL,
    resolved_by INT NULL CONSTRAINT FK_Malfunctions_ResolvedBy REFERENCES Users(id)
);

ALTER TABLE PreflightChecks ADD CONSTRAINT FK_PreflightChecks_Malfunction
    FOREIGN KEY (malfunction_id) REFERENCES Malfunctions(id);

-- 12. Исполнители
CREATE TABLE Contractors (
    id INT IDENTITY(1,1) PRIMARY KEY,
    name NVARCHAR(200) NOT NULL,
    inn NVARCHAR(12) NOT NULL UNIQUE,
    contact_info NVARCHAR(300) NULL,
    CONSTRAINT CK_Contractors_Inn CHECK (LEN(inn) = 10 AND DATALENGTH(inn) = 20 AND inn NOT LIKE N'%[^0-9]%')
);

-- 13. Справочник услуг наземного обслуживания
CREATE TABLE Services (
    id INT IDENTITY(1,1) PRIMARY KEY,
    name NVARCHAR(200) NOT NULL UNIQUE,
    unit NVARCHAR(30) NOT NULL
);

-- 14. Договоры с исполнителями (один исполнитель — один аэропорт, фиксированный срок)
CREATE TABLE Contracts (
    id INT IDENTITY(1,1) PRIMARY KEY,
    contract_number NVARCHAR(50) NOT NULL UNIQUE,
    contractor_id INT NOT NULL REFERENCES Contractors(id),
    airport_id INT NOT NULL REFERENCES Airports(id),
    start_date DATE NOT NULL,
    end_date DATE NOT NULL,
    notes NVARCHAR(500) NULL,
    CONSTRAINT CK_Contracts_Dates CHECK (end_date >= start_date)
);

-- 15. Фиксированные тарифы услуг по договору (одна услуга — одна цена на весь срок договора)
CREATE TABLE ContractServices (
    id INT IDENTITY(1,1) PRIMARY KEY,
    contract_id INT NOT NULL REFERENCES Contracts(id) ON DELETE CASCADE,
    service_id INT NOT NULL REFERENCES Services(id),
    price DECIMAL(12,2) NOT NULL CHECK (price > 0),
    CONSTRAINT UQ_ContractServices_ContractService UNIQUE (contract_id, service_id)
);

-- 16. Заявки на наземное обслуживание рейсов (+ реквизиты приёмки)
CREATE TABLE ServiceOrders (
    id INT IDENTITY(1,1) PRIMARY KEY,
    flight_id INT NOT NULL REFERENCES Flights(id),
    aircraft_id INT NOT NULL REFERENCES Aircrafts(id),
    contract_id INT NOT NULL REFERENCES Contracts(id),
    planned_date DATE NOT NULL,
    status NVARCHAR(20) NOT NULL DEFAULT N'Оформлена'
        CONSTRAINT CK_ServiceOrders_Status CHECK (status IN (N'Оформлена', N'Выполнена', N'Завершена', N'Отменена')),
    created_by INT NOT NULL REFERENCES Users(id),
    created_at DATETIME2 NOT NULL DEFAULT DATEADD(hour, 3, SYSUTCDATETIME()),
    notes NVARCHAR(500) NULL,
    performed_at DATETIME2 NULL,
    performed_by INT NULL REFERENCES Users(id),
    acceptance_doc_number NVARCHAR(50) NULL,
    accepted_at DATETIME2 NULL,
    accepted_by INT NULL REFERENCES Users(id),
    cancel_reason NVARCHAR(300) NULL,
    CONSTRAINT CK_ServiceOrders_Performed CHECK (
        status <> N'Выполнена'
        OR (performed_at IS NOT NULL AND performed_by IS NOT NULL)
    ),
    CONSTRAINT CK_ServiceOrders_Acceptance CHECK (
        status <> N'Завершена'
        OR (acceptance_doc_number IS NOT NULL AND performed_at IS NOT NULL
            AND accepted_at IS NOT NULL AND accepted_by IS NOT NULL)
    )
);

-- 17. Позиции заявки и приёмки
CREATE TABLE ServiceOrderItems (
    id INT IDENTITY(1,1) PRIMARY KEY,
    order_id INT NOT NULL REFERENCES ServiceOrders(id) ON DELETE CASCADE,
    contract_service_id INT NOT NULL REFERENCES ContractServices(id),
    ordered_qty DECIMAL(10,3) NOT NULL CONSTRAINT CK_ServiceOrderItems_OrderedQty CHECK (ordered_qty > 0),
    actual_qty DECIMAL(10,3) NULL CHECK (actual_qty IS NULL OR actual_qty >= 0),
    discrepancy_reason NVARCHAR(300) NULL,
    correction_reason NVARCHAR(300) NULL,
    corrected_by INT NULL REFERENCES Users(id),
    corrected_at DATETIME2 NULL,
    CONSTRAINT UQ_ServiceOrderItems_OrderTariff UNIQUE (order_id, contract_service_id)
);

-- 18. Входящие счета
CREATE TABLE Invoices (
    id INT IDENTITY(1,1) PRIMARY KEY,
    invoice_number NVARCHAR(50) NOT NULL,
    invoice_date DATE NOT NULL,
    contract_id INT NOT NULL REFERENCES Contracts(id),
    period_start DATE NOT NULL,
    period_end DATE NOT NULL,
    status NVARCHAR(20) NOT NULL DEFAULT N'На проверке'
        CONSTRAINT CK_Invoices_Status CHECK (status IN (N'На проверке', N'Согласован', N'Отклонён')),
    created_by INT NOT NULL REFERENCES Users(id),
    created_at DATETIME2 NOT NULL DEFAULT DATEADD(hour, 3, SYSUTCDATETIME()),
    reviewed_by INT NULL REFERENCES Users(id),
    reviewed_at DATETIME2 NULL,
    rejection_reason NVARCHAR(500) NULL,
    notes NVARCHAR(500) NULL,
    CONSTRAINT CK_Invoices_Period CHECK (period_end >= period_start),
    CONSTRAINT CK_Invoices_Rejection CHECK (
        status <> N'Отклонён'
        OR (rejection_reason IS NOT NULL AND LEN(LTRIM(RTRIM(rejection_reason))) > 0)
    )
);

-- 19. Позиции входящего счёта
CREATE TABLE InvoiceItems (
    id INT IDENTITY(1,1) PRIMARY KEY,
    invoice_id INT NOT NULL REFERENCES Invoices(id) ON DELETE CASCADE,
    service_id INT NOT NULL REFERENCES Services(id),
    billed_qty DECIMAL(10,3) NOT NULL CHECK (billed_qty > 0),
    billed_price DECIMAL(12,2) NOT NULL CHECK (billed_price >= 0)
);

-- ============================================================
-- Начальное заполнение (справочники и демонстрационные данные)
-- ============================================================

INSERT INTO Roles (code, name) VALUES
('dispatcher', N'Диспетчер по планированию полётов'),
('tech', N'Сотрудник технической службы'),
('ground', N'Специалист по наземному обслуживанию'),
('accountant', N'Бухгалтер');

INSERT INTO Airports (iata_code, name, city) VALUES
('LED', N'Пулково',     N'Санкт-Петербург'),
('SVO', N'Шереметьево', N'Москва'),
('AER', N'Сочи',        N'Сочи'),
('KZN', N'Казань',      N'Казань');

INSERT INTO Users (login, [password], full_name, role_id, airport_id) VALUES
(N'dispatcher', N'123', N'Иванова Елена Сергеевна',    1, NULL),
(N'tech_led',   N'123', N'Кузнецов Игорь Николаевич',  2, 1),
(N'ground',     N'123', N'Ковалёва Марина Викторовна', 3, NULL),
(N'accountant', N'123', N'Белова Светлана Андреевна',  4, NULL),
(N'tech_svo',   N'123', N'Соколов Дмитрий Алексеевич', 2, 2),
(N'tech_kzn',   N'123', N'Фёдоров Алексей Сергеевич',  2, 4),
(N'tech_aer',   N'123', N'Смирнов Андрей Викторович',  2, 3);

INSERT INTO AircraftTypes (name, passenger_capacity, required_pilots, required_attendants) VALUES
(N'Airbus A320',         180, 2, 4),
(N'Boeing 737-800',      189, 2, 4),
(N'Sukhoi Superjet 100',  98, 2, 2);

INSERT INTO Aircrafts (tail_number, aircraft_type_id, current_airport_id, status) VALUES
(N'RA-73101', 1, 1, N'Готов к вылету'),
(N'RA-73102', 1, 1, N'Готов к вылету'),
(N'RA-73205', 2, 1, N'Готов к вылету'),
(N'RA-89114', 3, 1, N'Готов к вылету'),
(N'RA-89115', 3, 1, N'Неисправен'),
(N'RA-89116', 3, 1, N'Готов к вылету'),
(N'RA-73103', 1, 2, N'Готов к вылету'),
(N'RA-73206', 2, 2, N'Готов к вылету'),
(N'RA-73207', 2, 3, N'Готов к вылету'),
(N'RA-89117', 3, 3, N'Готов к вылету'),
(N'RA-73104', 1, 4, N'Готов к вылету'),
(N'RA-89118', 3, 4, N'Готов к вылету');

INSERT INTO CrewMembers (full_name, position) VALUES
(N'Морозов Артем Владимирович',  N'Пилот'),
(N'Волков Сергей Олегович',      N'Пилот'),
(N'Лебедев Максим Игоревич',     N'Пилот'),
(N'Новиков Павел Денисович',     N'Пилот'),
(N'Орлов Кирилл Евгеньевич',     N'Пилот'),
(N'Козлова Анна Дмитриевна',     N'Бортпроводник'),
(N'Федорова Мария Алексеевна',   N'Бортпроводник'),
(N'Васильева Дарья Романовна',   N'Бортпроводник'),
(N'Михайлова Екатерина Юрьевна', N'Бортпроводник'),
(N'Павлова Наталья Игоревна',    N'Бортпроводник'),
(N'Семенова Алина Викторовна',   N'Бортпроводник');

INSERT INTO CrewQualifications (crew_member_id, aircraft_type_id) VALUES
(1, 1), (1, 2),
(2, 1),
(3, 1), (3, 3),
(4, 3),
(5, 1), (5, 2);

DECLARE @now DATETIME2 = DATEADD(HOUR, DATEDIFF(HOUR, 0, DATEADD(hour, 3, SYSUTCDATETIME())), 0);
DECLARE @today DATE = CAST(@now AS DATE);
DECLARE @year INT = YEAR(@today);
DECLARE @y_start DATE = DATEFROMPARTS(@year, 1, 1);
DECLARE @y_end DATE = DATEFROMPARTS(@year, 12, 31);
DECLARE @d_prev DATE = CASE WHEN @today > @y_start THEN DATEADD(DAY, -1, @today) ELSE @today END;

INSERT INTO Flights (flight_number, departure_airport_id, arrival_airport_id, aircraft_type_id, aircraft_id,
                     scheduled_departure, scheduled_arrival, status, needs_aircraft_replacement,
                     ground_service_completed, ground_service_completed_at, ground_service_completed_by,
                     actual_departure, actual_arrival) VALUES
(N'SU-1024', 1, 2, 1, 1, DATEADD(HOUR,   4, @now), DATEADD(MINUTE,  330, @now), N'Запланирован', 0, 0, NULL, NULL,
 NULL, NULL),
(N'SU-2410', 1, 3, 3, 5, DATEADD(HOUR,   8, @now), DATEADD(MINUTE,  680, @now), N'Запланирован', 1, 0, NULL, NULL,
 NULL, NULL),
(N'SU-0901', 4, 1, 1, 1, DATEADD(HOUR, -20, @now), DATEADD(HOUR,    -18, @now), N'Завершен',     0, 1, DATEADD(HOUR, -21, @now), 3,
 DATEADD(MINUTE, -1195, @now), DATEADD(MINUTE, -1078, @now));

INSERT INTO PreflightChecks (flight_id, aircraft_id, checked_by, checked_at,
                             fuselage_ok, wings_ok, landing_gear_ok, engines_ok, hydraulics_ok, lighting_ok, is_passed, comment) VALUES
(3, 1, 6, DATEADD(HOUR, -22, @now), 1, 1, 1, 1, 1, 1, 1, N'Замечаний нет'),
(1, 1, 2, DATEADD(HOUR,  -2, @now), 1, 1, 1, 1, 1, 1, 1, N'Замечаний нет');

UPDATE Flights SET preflight_check_id = 1 WHERE id = 3;
UPDATE Flights SET preflight_check_id = 2 WHERE id = 1;

INSERT INTO FlightCrewAssignments (flight_id, crew_member_id) VALUES
(1, 1), (1, 2), (1, 6), (1, 7), (1, 8), (1, 9),
(2, 3), (2, 4), (2, 10), (2, 11),
(3, 1), (3, 2), (3, 6), (3, 7), (3, 8), (3, 9);

INSERT INTO Malfunctions (aircraft_id, reported_at, description, severity, status) VALUES
(5, DATEADD(HOUR, -3, @now), N'Отказ датчика давления в гидросистеме', N'Критическая', N'Открыта');

INSERT INTO Contractors (name, inn, contact_info) VALUES
(N'ООО «Воздушные Ворота Северной Столицы»', N'7810248850', N'Санкт-Петербург, Пулково, +7 (812) 337-38-22'),
(N'АО «Газпромнефть-Аэро»',                  N'7838395412', N'Санкт-Петербург, +7 (812) 449-18-83'),
(N'АО «Международный аэропорт Казань»',      N'1659029754', N'Казань, Аэропорт, +7 (843) 267-88-07'),
(N'ООО «АэроСервис Демо»',                   N'7700000000', NULL);

INSERT INTO Services (name, unit) VALUES
(N'Заправка авиатопливом',             N'т'),
(N'Уборка салона',                     N'услуга'),
(N'Подача пассажирского трапа',        N'подача'),
(N'Буксировка ВС',                     N'операция'),
(N'Заправка питьевой водой',           N'услуга'),
(N'Обслуживание туалетных систем',     N'услуга'),
(N'Наземное электропитание',           N'ч'),
(N'Доставка пассажиров автобусом',     N'рейс'),
(N'Противообледенительная обработка',  N'л'),
(N'Бортовое питание',                  N'комплект');

INSERT INTO Contracts (contract_number, contractor_id, airport_id, start_date, end_date, notes) VALUES
(N'ДОГ-LED-НО-2026',  1, 1, @y_start, @y_end, N'Комплексное наземное обслуживание ВС в Пулково'),
(N'ДОГ-LED-ТЗК-2026', 2, 1, @y_start, @y_end, N'Авиатопливообеспечение в аэропорту Пулково'),
(N'ДОГ-KZN-НО-2026',  3, 4, @y_start, @y_end, N'Наземное обслуживание и заправка ВС в аэропорту Казань'),
(N'ДОГ-SVO-ТЗК-2026', 2, 2, @y_start, @y_end, N'Авиатопливообеспечение в аэропорту Шереметьево'),
(N'ДОГ-SVO-НО-2026',  4, 2, @y_start, @y_end, N'Наземное обслуживание ВС в аэропорту Шереметьево'),
(N'ДОГ-AER-НО-2026',  4, 3, @y_start, @y_end, N'Наземное обслуживание и заправка ВС в аэропорту Сочи');

-- Фиксированные тарифы на весь срок действия договора
INSERT INTO ContractServices (contract_id, service_id, price) VALUES
(1, 2,  5500.00), (1, 3, 3000.00), (1, 4, 8000.00), (1, 5, 2200.00),
(1, 6,  2500.00), (1, 7, 4500.00), (1, 8, 3500.00), (1, 9,  420.00), (1, 10, 650.00),
(2, 1, 72000.00),
(3, 2,  4800.00), (3, 3, 2800.00), (3, 4, 7500.00), (3, 1, 71000.00),
(4, 1, 73500.00);

INSERT INTO ContractServices (contract_id, service_id, price)
SELECT 5, service_id, price FROM ContractServices WHERE contract_id = 1
UNION ALL SELECT 6, service_id, price FROM ContractServices WHERE contract_id IN (1, 2);

-- Даты выполнения демонстрационных заявок совпадают с периодами счетов.
INSERT INTO ServiceOrders (flight_id, aircraft_id, contract_id,
                           planned_date, status, created_by, created_at, notes,
                           performed_at, performed_by,
                           acceptance_doc_number, accepted_at, accepted_by) VALUES
(3, 1, 3, @d_prev, N'Завершена', 3, DATEADD(HOUR, -1, CAST(@d_prev AS DATETIME2)),
 N'Подготовка рейса SU-0901 к вылету из Казани', @d_prev, 3,
 N'ЛУУ-KZN-0901', DATEADD(HOUR, 1, CAST(@d_prev AS DATETIME2)), 3),
(1, 1, 2, @today,  N'Завершена', 3, DATEADD(HOUR, -2, @now),
 N'Заправка рейса SU-1024 в Пулково', @now, 3,
 N'ЛУУ-ТЗК-1024', @now, 3),
(1, 1, 1, @today,  N'Оформлена', 3, DATEADD(HOUR,  -2, @now),
 N'Наземная обработка рейса SU-1024 в Пулково', NULL, NULL, NULL, NULL, NULL);

INSERT INTO ServiceOrderItems (order_id, contract_service_id, ordered_qty, actual_qty, discrepancy_reason) VALUES
(1, 11, 1.000, 1.000, NULL),
(1, 12, 2.000, 2.000, NULL),
(1, 13, 1.000, 1.000, NULL),
(2, 10, 8.000, 7.800, N'Фактическая заправка по расчёту КВС (остаток в баках)'),
(3, 1, 1.000, NULL, NULL),
(3, 2, 2.000, NULL, NULL),
(3, 3, 1.000, NULL, NULL);

-- Демонстрационные счета: 1) согласованный по Казани, 2) на проверке по ТЗК (расхождение по объёму +0.2 т)
INSERT INTO Invoices (invoice_number, invoice_date, contract_id, period_start, period_end, status,
                      created_by, created_at, reviewed_by, reviewed_at, notes) VALUES
(N'СЧ-KZN-101', @today, 3, @d_prev, @d_prev, N'Согласован', 4, DATEADD(HOUR, -1, @now), 4, DATEADD(MINUTE, -30, @now),
 N'Счёт за наземное обслуживание в Казани'),
(N'СЧ-ТЗК-204', @today, 2, @today,  @today,  N'На проверке', 4, @now, NULL, NULL,
 N'Входящий счёт за заправку (требует сверки объёма)');

INSERT INTO InvoiceItems (invoice_id, service_id, billed_qty, billed_price) VALUES
(1, 2, 1.000,  4800.00),
(1, 3, 2.000,  2800.00),
(1, 4, 1.000,  7500.00),
(2, 1, 8.000, 72000.00);
GO
