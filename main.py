from contextlib import contextmanager
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal
import secrets
from typing import Annotated, Literal

from fastapi import FastAPI, Header, HTTPException, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles
from pydantic import AfterValidator, BaseModel, BeforeValidator, ConfigDict, Field, StrictBool
import pyodbc

import db

app = FastAPI(title="АИС Авиакомпании")
app.mount("/static", StaticFiles(directory="static"), name="static")

SESSIONS: dict[str, int] = {}


# --- Глобальная обработка ошибок БД и бизнес-логики ---
@app.exception_handler(RequestValidationError)
async def validation_error_handler(request: Request, exc: RequestValidationError):
    error = exc.errors()[0]
    field = error["loc"][-1] if error["loc"] else None
    label = FIELD_NAMES.get(field, "Данные запроса")
    kind = error["type"]
    if field == "inn":
        detail = "ИНН должен содержать 10 цифр."
    elif kind == "string_too_long":
        detail = f"{label} — максимум {error['ctx']['max_length']} символов."
    elif kind in {"missing", "string_too_short", "too_short"}:
        detail = f"{label} — заполните обязательное поле."
    elif kind == "extra_forbidden":
        detail = "В запросе есть неподдерживаемое поле."
    else:
        detail = f"{label} — некорректное значение."
    return JSONResponse(status_code=422, content={"detail": detail})


@app.exception_handler(KeyError)
async def key_error_handler(request: Request, exc: KeyError):
    return JSONResponse(status_code=404, content={"detail": str(exc.args[0] if exc.args else "Запись не найдена")})


@app.exception_handler(ValueError)
async def value_error_handler(request: Request, exc: ValueError):
    return JSONResponse(status_code=400, content={"detail": str(exc)})


@app.exception_handler(PermissionError)
async def permission_error_handler(request: Request, exc: PermissionError):
    return JSONResponse(status_code=403, content={"detail": str(exc)})


@app.exception_handler(db.ScheduleConflict)
async def schedule_conflict_handler(request: Request, exc: db.ScheduleConflict):
    return JSONResponse(status_code=409, content={"detail": str(exc)})


@app.exception_handler(pyodbc.IntegrityError)
async def integrity_error_handler(request: Request, exc: pyodbc.IntegrityError):
    return JSONResponse(
        status_code=400,
        content={"detail": "Нарушение ограничений целостности БД (возможно, дубликат уникального поля)"},
    )


@app.exception_handler(pyodbc.OperationalError)
async def operational_error_handler(request: Request, exc: pyodbc.OperationalError):
    return JSONResponse(
        status_code=409,
        content={"detail": "Конфликт параллельного доступа или ошибка соединения с СУБД. Повторите запрос."},
    )


@app.exception_handler(pyodbc.Error)
async def database_error_handler(request: Request, exc: pyodbc.Error):
    return JSONResponse(status_code=500, content={"detail": "Ошибка при обращении к базе данных."})


# --- Подключение к БД и проверка прав ---
@contextmanager
def open_user_session(x_token: str | None = None, *roles: str, auth: bool = True):
    conn = db.get_connection()
    actor = None
    try:
        if auth:
            if not x_token or x_token not in SESSIONS:
                raise HTTPException(status_code=401, detail="Требуется авторизация")
            user = db.get_user_by_id(conn, SESSIONS[x_token])
            if not user:
                SESSIONS.pop(x_token, None)
                raise HTTPException(status_code=401, detail="Пользователь не найден")
            actor = db.get_user_profile(conn, user)
            if roles and actor["role_code"] not in roles:
                raise HTTPException(status_code=403, detail="Недостаточно прав для выполнения операции")
        yield conn, actor
    finally:
        conn.close()


@contextmanager
def open_session(x_token: str | None = None, *roles: str, auth: bool = True):
    with open_user_session(x_token, *roles, auth=auth) as (conn, _actor):
        yield conn


def _tech_airport_id(actor: dict) -> int | None:
    if actor["role_code"] == "tech":
        if actor.get("airport_id") is None:
            raise HTTPException(status_code=403, detail="Для сотрудника технической службы не назначен аэропорт")
        return actor["airport_id"]
    return None


def _dump_items(items: list[BaseModel]) -> list[dict]:
    result = []
    for item in items:
        data = item.model_dump()
        for k, v in data.items():
            if isinstance(v, Decimal):
                data[k] = float(v)
        result.append(data)
    return result


# --- Типы и модели валидации ---
def moscow_time(value: datetime) -> datetime:
    if value.tzinfo is None:
        return value
    return value.astimezone(timezone(timedelta(hours=3))).replace(tzinfo=None)


def require_date_time(value):
    if isinstance(value, datetime):
        return value
    if not isinstance(value, str) or len(value) < 16 or value[10] not in ("T", " "):
        raise ValueError("Укажите дату и время.")
    return value


ScheduleTime = Annotated[datetime, BeforeValidator(require_date_time), AfterValidator(moscow_time)]
RecordId = Annotated[int, Field(gt=0, le=2147483647)]
BodyId = Annotated[RecordId, Field(strict=True)]
PositiveMoney = Annotated[Decimal, Field(gt=0, max_digits=12, decimal_places=2)]
NonNegMoney = Annotated[Decimal, Field(ge=0, max_digits=12, decimal_places=2)]
PositiveQty = Annotated[Decimal, Field(gt=0, max_digits=10, decimal_places=3)]
NonNegQty = Annotated[Decimal, Field(ge=0, max_digits=10, decimal_places=3)]

FIELD_NAMES = {
    "login": "Логин", "password": "Пароль", "flight_number": "Номер рейса",
    "departure_airport_id": "Аэропорт вылета", "arrival_airport_id": "Аэропорт прилёта",
    "aircraft_type_id": "Тип самолёта", "scheduled_departure": "Время вылета",
    "scheduled_arrival": "Время прилёта", "actual_departure": "Фактическое время вылета",
    "actual_arrival": "Фактическое время прибытия", "change_reason": "Причина изменения",
    "status": "Статус", "aircraft_id": "Самолёт", "crew_ids": "Состав экипажа",
    "severity": "Критичность", "description": "Описание", "airport_id": "Аэропорт",
    "resolved_at": "Дата и время устранения",
    "resolution_description": "Описание выполненных работ",
    "resolution_doc_number": "Номер подтверждающего документа",
    "name": "Наименование", "inn": "ИНН", "contact_info": "Контакты",
    "unit": "Единица измерения",
    "contract_number": "Номер договора", "contractor_id": "Исполнитель", "contract_id": "Договор",
    "start_date": "Дата начала", "end_date": "Дата окончания", "price": "Цена тарифа",
    "planned_date": "Плановая дата обслуживания", "items": "Позиции",
    "ordered_qty": "Заказанное количество", "actual_qty": "Фактическое количество",
    "acceptance_doc_number": "Номер документа приёмки",
    "correction_reason": "Причина корректировки",
    "invoice_number": "Номер счёта", "invoice_date": "Дата счёта",
    "period_start": "Начало расчётного периода", "period_end": "Окончание расчётного периода",
    "billed_qty": "Предъявленное количество", "billed_price": "Цена в счёте",
    "rejection_reason": "Причина отклонения",
    "fuselage_ok": "Фюзеляж", "wings_ok": "Крылья и оперение",
    "landing_gear_ok": "Шасси", "engines_ok": "Двигатели",
    "hydraulics_ok": "Гидравлическая система", "lighting_ok": "Светотехническое оборудование",
    "comment": "Комментарий", "malfunction_severity": "Критичность неисправности",
}


class LoginRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    login: str = Field(min_length=1, max_length=50, pattern=r"\S")
    password: str = Field(min_length=1, max_length=255, pattern=r"\S")


class InputModel(BaseModel):
    model_config = ConfigDict(str_strip_whitespace=True, extra="forbid")


class FlightCreate(InputModel):
    flight_number: str = Field(min_length=1, max_length=20)
    departure_airport_id: BodyId
    arrival_airport_id: BodyId
    aircraft_type_id: BodyId
    scheduled_departure: ScheduleTime
    scheduled_arrival: ScheduleTime


class FlightUpdate(InputModel):
    status: Literal["Выполняется", "Завершен", "Отменен"] | None = None
    scheduled_departure: ScheduleTime | None = None
    scheduled_arrival: ScheduleTime | None = None
    actual_departure: ScheduleTime | None = None
    actual_arrival: ScheduleTime | None = None
    change_reason: str | None = Field(default=None, max_length=255)


class GroundServiceConfirmRequest(InputModel):
    completed: bool = True


class PreflightCheckCreate(InputModel):
    fuselage_ok: StrictBool
    wings_ok: StrictBool
    landing_gear_ok: StrictBool
    engines_ok: StrictBool
    hydraulics_ok: StrictBool
    lighting_ok: StrictBool
    comment: str | None = Field(default=None, max_length=500)
    malfunction_severity: Literal["Некритическая", "Критическая"] | None = None


class AssignAircraftRequest(InputModel):
    aircraft_id: BodyId


class AssignCrewRequest(InputModel):
    crew_ids: list[BodyId] = Field(min_length=1)


class MalfunctionCreate(InputModel):
    aircraft_id: BodyId
    severity: Literal["Критическая", "Некритическая"]
    description: str = Field(min_length=1, max_length=500)


class MalfunctionResolve(InputModel):
    resolved_at: ScheduleTime
    resolution_description: str = Field(min_length=1, max_length=500)
    resolution_doc_number: str = Field(min_length=1, max_length=50)


class ContractorSave(InputModel):
    name: str = Field(min_length=1, max_length=200)
    inn: str = Field(pattern=r"^[0-9]{10}$")
    contact_info: str | None = Field(default=None, max_length=300)


class ContractSave(InputModel):
    contract_number: str = Field(min_length=1, max_length=50)
    contractor_id: BodyId
    airport_id: BodyId
    start_date: date
    end_date: date
    notes: str | None = Field(default=None, max_length=500)


class TariffCreate(InputModel):
    service_id: BodyId
    price: PositiveMoney


class OrderItemCreate(InputModel):
    contract_id: BodyId
    service_id: BodyId
    ordered_qty: PositiveQty


class ServiceOrderCreate(InputModel):
    flight_id: BodyId
    planned_date: date
    notes: str | None = Field(default=None, max_length=500)
    items: list[OrderItemCreate] = Field(min_length=1)


class OrderCancelRequest(InputModel):
    cancel_reason: str | None = Field(default=None, max_length=300)


class OrderItemAccept(InputModel):
    item_id: BodyId
    actual_qty: NonNegQty
    discrepancy_reason: str | None = Field(default=None, max_length=300)


class ServiceOrderAccept(InputModel):
    acceptance_doc_number: str = Field(min_length=1, max_length=50)
    items: list[OrderItemAccept] = Field(min_length=1)


class OrderAcceptanceCorrect(InputModel):
    item_id: BodyId
    actual_qty: NonNegQty
    correction_reason: str = Field(min_length=1, max_length=300)


class InvoiceItemInput(InputModel):
    service_id: BodyId
    billed_qty: PositiveQty
    billed_price: NonNegMoney


class InvoiceCreate(InputModel):
    invoice_number: str = Field(min_length=1, max_length=50)
    invoice_date: date
    contract_id: BodyId
    period_start: date
    period_end: date
    notes: str | None = Field(default=None, max_length=500)
    items: list[InvoiceItemInput] = Field(min_length=1)


class InvoiceReview(InputModel):
    decision: Literal["Согласован", "Отклонён"]
    rejection_reason: str | None = Field(default=None, max_length=500)


# --- Главная страница и авторизация ---
@app.get("/")
def index():
    return FileResponse("static/index.html")


@app.post("/api/auth/login")
def login(payload: LoginRequest):
    with open_session(auth=False) as conn:
        user = db.get_user_by_login(conn, payload.login.strip())
        if not user or user["password"] != payload.password:
            raise HTTPException(status_code=401, detail="Неверный логин или пароль")
        token = secrets.token_hex(24)
        SESSIONS[token] = user["id"]
        return {"token": token, "user": db.get_user_profile(conn, user)}


@app.post("/api/auth/logout")
def logout(x_token: str | None = Header(default=None)):
    if x_token:
        SESSIONS.pop(x_token, None)
    return {"ok": True}


@app.get("/api/references")
def get_references(x_token: str | None = Header(default=None)):
    with open_session(x_token) as conn:
        return db.get_references(conn)


# --- Рейсы ---
_FLIGHT_READ_ROLES = ("dispatcher", "ground", "tech")


@app.get("/api/flights")
def list_flights(x_token: str | None = Header(default=None)):
    with open_user_session(x_token, *_FLIGHT_READ_ROLES) as (conn, actor):
        return db.list_flights(conn, departure_airport_id=_tech_airport_id(actor))


@app.post("/api/flights")
def create_flight(payload: FlightCreate, x_token: str | None = Header(default=None)):
    with open_session(x_token, "dispatcher") as conn:
        return db.create_flight(
            conn, payload.flight_number, payload.departure_airport_id, payload.arrival_airport_id,
            payload.aircraft_type_id, payload.scheduled_departure, payload.scheduled_arrival,
        )


@app.put("/api/flights/{flight_id}")
def update_flight(flight_id: RecordId, payload: FlightUpdate, x_token: str | None = Header(default=None)):
    with open_session(x_token, "dispatcher") as conn:
        return db.update_flight(
            conn, flight_id, payload.status, payload.scheduled_departure,
            payload.scheduled_arrival, payload.change_reason,
            payload.actual_departure, payload.actual_arrival,
        )


@app.post("/api/flights/{flight_id}/preflight-check")
def create_preflight_check(
    flight_id: RecordId, payload: PreflightCheckCreate, x_token: str | None = Header(default=None)
):
    with open_user_session(x_token, "tech") as (conn, actor):
        return db.create_preflight_check(
            conn, flight_id, actor["id"], _tech_airport_id(actor),
            payload.fuselage_ok, payload.wings_ok, payload.landing_gear_ok,
            payload.engines_ok, payload.hydraulics_ok, payload.lighting_ok,
            payload.comment, payload.malfunction_severity,
        )


@app.get("/api/preflight-checks/{check_id}")
def get_preflight_check(check_id: RecordId, x_token: str | None = Header(default=None)):
    with open_session(x_token, "tech") as conn:
        return db.get_preflight_check(conn, check_id)


@app.post("/api/flights/{flight_id}/ground-service")
def confirm_ground_service(
    flight_id: RecordId, payload: GroundServiceConfirmRequest, x_token: str | None = Header(default=None)
):
    with open_user_session(x_token, "ground") as (conn, actor):
        return db.confirm_ground_service(conn, flight_id, actor["id"], payload.completed)


@app.get("/api/flights/{flight_id}/orders")
def list_flight_orders(flight_id: RecordId, x_token: str | None = Header(default=None)):
    with open_session(x_token, "ground", "accountant") as conn:
        return db.list_service_orders(conn, flight_id=flight_id)


@app.get("/api/flights/{flight_id}/available-aircrafts")
def available_aircrafts(flight_id: RecordId, x_token: str | None = Header(default=None)):
    with open_session(x_token, "dispatcher") as conn:
        return db.get_available_aircrafts(conn, flight_id)


@app.post("/api/flights/{flight_id}/assign-aircraft")
def assign_aircraft(flight_id: RecordId, payload: AssignAircraftRequest, x_token: str | None = Header(default=None)):
    with open_session(x_token, "dispatcher") as conn:
        return db.assign_aircraft(conn, flight_id, payload.aircraft_id)


@app.get("/api/flights/{flight_id}/available-crew")
def available_crew(flight_id: RecordId, x_token: str | None = Header(default=None)):
    with open_session(x_token, "dispatcher") as conn:
        return db.get_available_crew(conn, flight_id)


@app.post("/api/flights/{flight_id}/assign-crew")
def assign_crew(flight_id: RecordId, payload: AssignCrewRequest, x_token: str | None = Header(default=None)):
    with open_session(x_token, "dispatcher") as conn:
        return db.assign_crew(conn, flight_id, payload.crew_ids)


# --- Авиапарк (предзаполненный реестр, только просмотр) ---
@app.get("/api/aircrafts")
def list_aircrafts(x_token: str | None = Header(default=None)):
    with open_session(x_token, "dispatcher", "tech", "accountant") as conn:
        return db.list_aircrafts(conn)


# --- Экипажи (предзаполненный справочник, только просмотр) ---
@app.get("/api/crew")
def list_crew(x_token: str | None = Header(default=None)):
    with open_session(x_token, "dispatcher") as conn:
        return db.list_crew(conn)


# --- Технический контроль (неисправности и предполётные осмотры) ---
@app.get("/api/technical-control")
def get_technical_control(x_token: str | None = Header(default=None)):
    with open_session(x_token, "tech") as conn:
        return db.get_technical_control_data(conn)


@app.post("/api/malfunctions")
def create_malfunction(payload: MalfunctionCreate, x_token: str | None = Header(default=None)):
    with open_user_session(x_token, "tech") as (conn, actor):
        return db.create_malfunction(
            conn, payload.aircraft_id, payload.severity, payload.description,
            user_airport_id=_tech_airport_id(actor),
        )


@app.post("/api/malfunctions/{malf_id}/resolve")
def resolve_malfunction(
    malf_id: RecordId, payload: MalfunctionResolve, x_token: str | None = Header(default=None)
):
    with open_user_session(x_token, "tech") as (conn, actor):
        return db.resolve_malfunction(
            conn, malf_id, payload.resolved_at, payload.resolution_description,
            payload.resolution_doc_number, actor["id"], user_airport_id=_tech_airport_id(actor),
        )


# --- Исполнители, услуги, договоры, фиксированные тарифы ---
_CONTRACT_READ_ROLES = ("accountant", "ground")


@app.get("/api/contractors")
def list_contractors(x_token: str | None = Header(default=None)):
    with open_session(x_token, *_CONTRACT_READ_ROLES) as conn:
        return db.list_contractors(conn)


@app.post("/api/contractors")
def create_contractor(payload: ContractorSave, x_token: str | None = Header(default=None)):
    with open_session(x_token, "accountant") as conn:
        return db.save_contractor(conn, None, payload.name, payload.inn, payload.contact_info)


@app.put("/api/contractors/{contractor_id}")
def update_contractor(contractor_id: RecordId, payload: ContractorSave, x_token: str | None = Header(default=None)):
    with open_session(x_token, "accountant") as conn:
        return db.save_contractor(conn, contractor_id, payload.name, payload.inn, payload.contact_info)


@app.delete("/api/contractors/{contractor_id}")
def delete_contractor(contractor_id: RecordId, x_token: str | None = Header(default=None)):
    with open_session(x_token, "accountant") as conn:
        return db.delete_contractor(conn, contractor_id)


@app.get("/api/services")
def list_services(x_token: str | None = Header(default=None)):
    with open_session(x_token, *_CONTRACT_READ_ROLES) as conn:
        return db.list_services(conn)


@app.get("/api/contracts")
def list_contracts(x_token: str | None = Header(default=None)):
    with open_session(x_token, *_CONTRACT_READ_ROLES) as conn:
        return db.list_contracts(conn)


@app.get("/api/contracts/available-services")
def available_contract_services(
    airport_id: RecordId, service_date: date,
    x_token: str | None = Header(default=None),
):
    with open_session(x_token, *_CONTRACT_READ_ROLES) as conn:
        return db.get_available_contract_services(conn, airport_id, service_date)


@app.get("/api/contracts/{contract_id}")
def get_contract_card(contract_id: RecordId, x_token: str | None = Header(default=None)):
    with open_session(x_token, *_CONTRACT_READ_ROLES) as conn:
        return db.get_contract_card(conn, contract_id)


@app.post("/api/contracts")
def create_contract(payload: ContractSave, x_token: str | None = Header(default=None)):
    with open_session(x_token, "accountant") as conn:
        return db.save_contract(
            conn, None, payload.contract_number, payload.contractor_id,
            payload.airport_id, payload.start_date, payload.end_date, payload.notes,
        )


@app.put("/api/contracts/{contract_id}")
def update_contract(contract_id: RecordId, payload: ContractSave, x_token: str | None = Header(default=None)):
    with open_session(x_token, "accountant") as conn:
        return db.save_contract(
            conn, contract_id, payload.contract_number, payload.contractor_id,
            payload.airport_id, payload.start_date, payload.end_date, payload.notes,
        )


@app.delete("/api/contracts/{contract_id}")
def delete_contract(contract_id: RecordId, x_token: str | None = Header(default=None)):
    with open_session(x_token, "accountant") as conn:
        return db.delete_contract(conn, contract_id)


@app.post("/api/contracts/{contract_id}/tariffs")
def add_contract_tariff(contract_id: RecordId, payload: TariffCreate, x_token: str | None = Header(default=None)):
    with open_session(x_token, "accountant") as conn:
        return db.add_contract_tariff(conn, contract_id, payload.service_id, payload.price)


@app.delete("/api/tariffs/{tariff_id}")
def delete_contract_tariff(tariff_id: RecordId, x_token: str | None = Header(default=None)):
    with open_session(x_token, "accountant") as conn:
        return db.delete_contract_tariff(conn, tariff_id)


# --- Заявки на наземное обслуживание ---
@app.get("/api/orders")
def list_orders(x_token: str | None = Header(default=None)):
    with open_session(x_token, *_CONTRACT_READ_ROLES) as conn:
        return db.list_service_orders(conn)


@app.get("/api/orders/{order_id}")
def get_order_card(order_id: RecordId, x_token: str | None = Header(default=None)):
    with open_session(x_token, *_CONTRACT_READ_ROLES) as conn:
        return db.get_order_card(conn, order_id)


@app.post("/api/orders")
def create_order(payload: ServiceOrderCreate, x_token: str | None = Header(default=None)):
    with open_user_session(x_token, "ground") as (conn, actor):
        numbers = db.create_service_orders(
            conn, payload.flight_id, payload.planned_date, payload.notes,
            _dump_items(payload.items), actor["id"],
        )
        return {"success": True, "order_numbers": numbers}


@app.post("/api/orders/{order_id}/perform")
def perform_order(order_id: RecordId, x_token: str | None = Header(default=None)):
    with open_user_session(x_token, "ground") as (conn, actor):
        return db.perform_service_order(conn, order_id, actor["id"])


@app.post("/api/orders/{order_id}/cancel")
def cancel_order(order_id: RecordId, payload: OrderCancelRequest, x_token: str | None = Header(default=None)):
    with open_session(x_token, "ground") as conn:
        return db.cancel_service_order(conn, order_id, payload.cancel_reason)


@app.post("/api/orders/{order_id}/accept")
def accept_order(order_id: RecordId, payload: ServiceOrderAccept, x_token: str | None = Header(default=None)):
    with open_user_session(x_token, "ground") as (conn, actor):
        return db.accept_service_order(
            conn, order_id, payload.acceptance_doc_number,
            _dump_items(payload.items), actor["id"],
        )


@app.post("/api/orders/{order_id}/correct")
def correct_order(order_id: RecordId, payload: OrderAcceptanceCorrect, x_token: str | None = Header(default=None)):
    with open_user_session(x_token, "ground") as (conn, actor):
        return db.correct_order_acceptance(
            conn, order_id, payload.item_id, payload.actual_qty, payload.correction_reason, actor["id"]
        )


# --- Счета и сверка ---
@app.get("/api/invoices")
def list_invoices(x_token: str | None = Header(default=None)):
    with open_session(x_token, "accountant") as conn:
        return db.list_invoices(conn)


@app.get("/api/invoices/{invoice_id}")
def get_invoice_card(invoice_id: RecordId, x_token: str | None = Header(default=None)):
    with open_session(x_token, "accountant") as conn:
        return db.get_invoice_card(conn, invoice_id)


@app.post("/api/invoices")
def create_invoice(payload: InvoiceCreate, x_token: str | None = Header(default=None)):
    with open_user_session(x_token, "accountant") as (conn, actor):
        return db.create_invoice(
            conn, payload.invoice_number, payload.invoice_date, payload.contract_id,
            payload.period_start, payload.period_end, payload.notes, _dump_items(payload.items), actor["id"],
        )


@app.post("/api/invoices/{invoice_id}/review")
def review_invoice(invoice_id: RecordId, payload: InvoiceReview, x_token: str | None = Header(default=None)):
    with open_user_session(x_token, "accountant") as (conn, actor):
        return db.review_invoice(conn, invoice_id, payload.decision, payload.rejection_reason, actor["id"])


@contextmanager
def open_report_session(x_token: str | None):
    with open_session(x_token, "accountant") as conn:
        if db.REPORT_DB_NAME is None:
            yield conn
        else:
            report_conn = db.get_report_connection()
            try:
                yield report_conn
            finally:
                report_conn.close()


# --- Финансовая отчётность ---
@app.get("/api/reports/ground")
def report_ground(date_from: date, date_to: date, x_token: str | None = Header(default=None)):
    with open_report_session(x_token) as conn:
        return db.report_ground_expenses(conn, date_from, date_to)


@app.get("/api/reports/contractors")
def report_contractors(date_from: date, date_to: date, x_token: str | None = Header(default=None)):
    with open_report_session(x_token) as conn:
        return db.report_contractor_expenses(conn, date_from, date_to)


@app.get("/api/reports/invoices")
def report_invoices(date_from: date, date_to: date, x_token: str | None = Header(default=None)):
    with open_report_session(x_token) as conn:
        return db.report_invoice_discrepancies(conn, date_from, date_to)
