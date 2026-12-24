-- 2.1 Создание 10 статей (переносятся таблица и PK, без FK и триггеров)
USE AirlineAIS;
GO

EXEC sp_addarticle @publication = N'AirlineAIS_Reports', @article = N'Airports',          @source_object = N'Airports',          @vertical_partition = N'true';
EXEC sp_addarticle @publication = N'AirlineAIS_Reports', @article = N'Flights',           @source_object = N'Flights',           @vertical_partition = N'true';
EXEC sp_addarticle @publication = N'AirlineAIS_Reports', @article = N'Contractors',       @source_object = N'Contractors',       @vertical_partition = N'true';
EXEC sp_addarticle @publication = N'AirlineAIS_Reports', @article = N'Contracts',         @source_object = N'Contracts',         @vertical_partition = N'true';
EXEC sp_addarticle @publication = N'AirlineAIS_Reports', @article = N'Services',          @source_object = N'Services',          @vertical_partition = N'true';
EXEC sp_addarticle @publication = N'AirlineAIS_Reports', @article = N'ContractServices',  @source_object = N'ContractServices',  @vertical_partition = N'true';
EXEC sp_addarticle @publication = N'AirlineAIS_Reports', @article = N'ServiceOrders',     @source_object = N'ServiceOrders',     @vertical_partition = N'true';
EXEC sp_addarticle @publication = N'AirlineAIS_Reports', @article = N'ServiceOrderItems', @source_object = N'ServiceOrderItems', @vertical_partition = N'true';
EXEC sp_addarticle @publication = N'AirlineAIS_Reports', @article = N'Invoices',          @source_object = N'Invoices',          @vertical_partition = N'true';
EXEC sp_addarticle @publication = N'AirlineAIS_Reports', @article = N'InvoiceItems',      @source_object = N'InvoiceItems',      @vertical_partition = N'true';
GO

-- 2.2 Вертикальная фрагментация (отбор только столбцов, используемых в отчётах UC-17)
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Airports', @column = N'id',        @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Airports', @column = N'iata_code', @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Airports', @column = N'city',      @operation = N'add';

EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Flights', @column = N'id',                   @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Flights', @column = N'flight_number',        @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Flights', @column = N'departure_airport_id', @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Flights', @column = N'arrival_airport_id',   @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Flights', @column = N'scheduled_departure',  @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Flights', @column = N'status',               @operation = N'add';

EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Contractors', @column = N'id',   @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Contractors', @column = N'name', @operation = N'add';

EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Contracts', @column = N'id',              @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Contracts', @column = N'contract_number', @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Contracts', @column = N'contractor_id',   @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Contracts', @column = N'airport_id',      @operation = N'add';

EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Services', @column = N'id',   @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Services', @column = N'name', @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Services', @column = N'unit', @operation = N'add';

EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'ContractServices', @column = N'id',         @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'ContractServices', @column = N'service_id', @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'ContractServices', @column = N'price',      @operation = N'add';

EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'ServiceOrders', @column = N'id',           @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'ServiceOrders', @column = N'flight_id',    @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'ServiceOrders', @column = N'contract_id',  @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'ServiceOrders', @column = N'status',       @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'ServiceOrders', @column = N'performed_at', @operation = N'add';

EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'ServiceOrderItems', @column = N'id',                  @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'ServiceOrderItems', @column = N'order_id',            @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'ServiceOrderItems', @column = N'contract_service_id', @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'ServiceOrderItems', @column = N'ordered_qty',         @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'ServiceOrderItems', @column = N'actual_qty',          @operation = N'add';

EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Invoices', @column = N'id',               @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Invoices', @column = N'invoice_number',   @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Invoices', @column = N'invoice_date',     @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Invoices', @column = N'contract_id',      @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Invoices', @column = N'period_start',     @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Invoices', @column = N'period_end',       @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Invoices', @column = N'status',           @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'Invoices', @column = N'rejection_reason', @operation = N'add';

EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'InvoiceItems', @column = N'id',           @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'InvoiceItems', @column = N'invoice_id',   @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'InvoiceItems', @column = N'service_id',   @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'InvoiceItems', @column = N'billed_qty',   @operation = N'add';
EXEC sp_articlecolumn @publication = N'AirlineAIS_Reports', @article = N'InvoiceItems', @column = N'billed_price', @operation = N'add';
GO

-- 2.3 Горизонтальная фрагментация (фильтры строк) и представления синхронизации
EXEC sp_articlefilter
    @publication = N'AirlineAIS_Reports',
    @article = N'ServiceOrders',
    @filter_name = N'fltr_Reports_ServiceOrders',
    @filter_clause = N'[status] = N''Завершена''';

EXEC sp_articlefilter
    @publication = N'AirlineAIS_Reports',
    @article = N'ServiceOrderItems',
    @filter_name = N'fltr_Reports_ServiceOrderItems',
    @filter_clause = N'[actual_qty] IS NOT NULL';

EXEC sp_articleview @publication = N'AirlineAIS_Reports', @article = N'Airports',          @view_name = N'sync_Reports_Airports';
EXEC sp_articleview @publication = N'AirlineAIS_Reports', @article = N'Flights',           @view_name = N'sync_Reports_Flights';
EXEC sp_articleview @publication = N'AirlineAIS_Reports', @article = N'Contractors',       @view_name = N'sync_Reports_Contractors';
EXEC sp_articleview @publication = N'AirlineAIS_Reports', @article = N'Contracts',         @view_name = N'sync_Reports_Contracts';
EXEC sp_articleview @publication = N'AirlineAIS_Reports', @article = N'Services',          @view_name = N'sync_Reports_Services';
EXEC sp_articleview @publication = N'AirlineAIS_Reports', @article = N'ContractServices',  @view_name = N'sync_Reports_ContractServices';
EXEC sp_articleview @publication = N'AirlineAIS_Reports', @article = N'ServiceOrders',     @view_name = N'sync_Reports_ServiceOrders',
    @filter_clause = N'[status] = N''Завершена''';
EXEC sp_articleview @publication = N'AirlineAIS_Reports', @article = N'ServiceOrderItems', @view_name = N'sync_Reports_ServiceOrderItems',
    @filter_clause = N'[actual_qty] IS NOT NULL';
EXEC sp_articleview @publication = N'AirlineAIS_Reports', @article = N'Invoices',          @view_name = N'sync_Reports_Invoices';
EXEC sp_articleview @publication = N'AirlineAIS_Reports', @article = N'InvoiceItems',      @view_name = N'sync_Reports_InvoiceItems';
GO
