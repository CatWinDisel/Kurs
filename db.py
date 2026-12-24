from contextlib import contextmanager
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal
import json
import os
import re
from typing import Any

import pyodbc

# AIRLINEAIS_DB позволяет запускать тесты на отдельной базе.
DB_SERVER = os.getenv("AIRLINEAIS_SERVER", "localhost")
DB_DRIVER = "ODBC Driver 18 for SQL Server"
DB_NAME = os.getenv("AIRLINEAIS_DB", "AirlineAIS")
REPORT_DB_NAME = os.getenv("AIRLINEAIS_REPORT_DB") or None


def connection_string(database: str, server: str = DB_SERVER) -> str:
    return (
        f"DRIVER={{{DB_DRIVER}}};SERVER={server};DATABASE={database};"
        "Trusted_Connection=yes;Encrypt=yes;TrustServerCertificate=yes;"
    )


CONN_STR = connection_string(DB_NAME)


def get_connection() -> pyodbc.Connection:
    return pyodbc.connect(CONN_STR, autocommit=True)


def get_report_connection() -> pyodbc.Connection:
    return pyodbc.connect(connection_string(REPORT_DB_NAME or DB_NAME), autocommit=True)


def _serialize_val(val: Any) -> Any:
    if isinstance(val, date):
        return val.isoformat()
    if isinstance(val, Decimal):
        return float(val)
    return val


def fetch_all(cur: pyodbc.Cursor) -> list[dict]:
    cols = [col[0] for col in cur.description]
    return [{c: _serialize_val(v) for c, v in zip(cols, row)} for row in cur.fetchall()]


class ScheduleConflict(Exception):
    pass


_AIRCRAFT_KEYS = ("id", "tail_number", "aircraft_type_id", "current_airport_id", "status")
_FLIGHT_KEYS = (
    "id", "flight_number", "departure_airport_id", "arrival_airport_id",
    "aircraft_type_id", "aircraft_id", "scheduled_departure", "scheduled_arrival",
    "actual_departure", "actual_arrival",
    "status", "change_reason", "needs_aircraft_replacement",
    "preflight_check_id", "preflight_check_passed", "preflight_malfunction_id",
    "preflight_check_at", "preflight_check_by", "preflight_check_by_name",
    "has_earlier_scheduled_flight",
    "ground_service_completed", "ground_service_completed_at", "ground_service_completed_by",
    "ground_service_completed_by_name", "ground_service_status", "arrival_service_status",
    "ground_orders_total", "ground_orders_open",
    "ground_orders_departure", "ground_orders_departure_pending",
)


def _translate_error(error: pyodbc.Error):
    if len(error.args) >= 2 and error.args[0] in ("42000", "01003"):
        match = re.search(r"\[SQL Server\]([^\r\n\[\]]+?) \((51\d{3})\)(?: \(SQL\w+\))?$", str(error.args[1]))
        if match:
            message, code = match[1], int(match[2])
            if code == 51001:
                raise KeyError(message) from error
            if code == 51002:
                raise ValueError(message) from error
            if code == 51003:
                raise PermissionError(message) from error
            if code == 51004:
                raise ScheduleConflict(message) from error
    if error.args and error.args[0] == "40001":
        raise pyodbc.OperationalError(*error.args) from error
    raise error


def _execute(conn: pyodbc.Connection, statement: str, *params) -> list[dict] | dict:
    cur = conn.cursor()
    try:
        cur.execute(statement, *params)
        return {"success": True} if cur.description is None else fetch_all(cur)
    except pyodbc.Error as error:
        _translate_error(error)
    finally:
        cur.close()


def _read_one(conn: pyodbc.Connection, statement: str, *params) -> dict | None:
    rows = _execute(conn, statement, *params)
    return rows[0] if rows else None


@contextmanager
def _tx(conn: pyodbc.Connection, lock: bool = False):
    """Транзакция SQL Server для простых многошаговых операций из db.py."""
    conn.autocommit = False
    cur = conn.cursor()
    try:
        if lock:
            cur.execute("EXEC dbo.LockSchedule")
        yield cur
        conn.commit()
    except pyodbc.Error as error:
        conn.rollback()
        _translate_error(error)
    except Exception:
        conn.rollback()
        raise
    finally:
        cur.close()
        conn.autocommit = True


def _as_bool(rows: list[dict], *keys: str) -> list[dict]:
    for r in rows:
        for k in keys:
            r[k] = bool(r[k])
    return rows


def _airport(row: dict, side: str) -> dict:
    return {
        "id": row[f"{side}_airport_id"], "iata_code": row[f"{side}_iata"],
        "name": row[f"{side}_name"], "city": row[f"{side}_city"],
    }


# --- Пользователи, роли и права ---
def get_user_by_login(conn: pyodbc.Connection, login: str) -> dict | None:
    return _read_one(
        conn, "SELECT id, login, [password], full_name, role_id, airport_id FROM dbo.Users WHERE LOWER(login) = LOWER(?)", login
    )


def get_user_by_id(conn: pyodbc.Connection, user_id: int) -> dict | None:
    return _read_one(conn, "SELECT id, login, full_name, role_id, airport_id FROM dbo.Users WHERE id = ?", user_id)


def get_user_profile(conn: pyodbc.Connection, user: dict) -> dict:
    role = _read_one(conn, """
        SELECT name, code FROM dbo.Roles WHERE id = ?
    """, user["role_id"])
    if not role:
        raise KeyError("Роль пользователя не найдена.")
    airport = (
        _read_one(conn, "SELECT id, iata_code, name, city FROM dbo.Airports WHERE id = ?", user["airport_id"])
        if user.get("airport_id") is not None else None
    )
    return {
        "id": user["id"], "login": user["login"], "full_name": user["full_name"],
        "role": role["name"],
        "airport_id": user.get("airport_id"),
        "airport": airport,
        "role_code": role["code"],
    }


def get_references(conn: pyodbc.Connection) -> dict:
    return {
        "airports": _execute(conn, "SELECT id, iata_code, name, city FROM dbo.Airports ORDER BY id"),
        "aircraft_types": _execute(conn, "SELECT id, name, passenger_capacity FROM dbo.AircraftTypes ORDER BY id"),
    }


# --- Рейсы ---
def list_flights(conn: pyodbc.Connection, departure_airport_id: int | None = None) -> list[dict]:
    where = "WHERE f.departure_airport_id = ?" if departure_airport_id is not None else ""
    params = (departure_airport_id,) if departure_airport_id is not None else ()
    rows = _execute(conn, f"""
        SELECT f.*, c.id AS crew_member_id, c.full_name AS crew_name,
               c.position AS crew_position
        FROM dbo.v_FlightRoutes f
        LEFT JOIN dbo.v_FlightCrew c ON c.flight_id = f.id
        {where}
        ORDER BY f.id DESC, c.id
    """, *params)
    cards = {}
    for row in rows:
        rec = cards.get(row["id"])
        if rec is None:
            rec = {k: row[k] for k in _FLIGHT_KEYS}
            rec.update(
                needs_aircraft_replacement=bool(row["needs_aircraft_replacement"]),
                preflight_check_passed=bool(row["preflight_check_passed"]),
                has_earlier_scheduled_flight=bool(row["has_earlier_scheduled_flight"]),
                ground_service_completed=bool(row["ground_service_completed"]),
                departure_airport=_airport(row, "departure"),
                arrival_airport=_airport(row, "arrival"),
                aircraft_type={
                    "id": row["aircraft_type_id"], "name": row["aircraft_type_name"],
                    "passenger_capacity": row["passenger_capacity"],
                },
                aircraft=None if row["aircraft_id"] is None else {
                    "id": row["aircraft_id"], "tail_number": row["tail_number"],
                    "aircraft_type_id": row["assigned_aircraft_type_id"],
                    "status": row["aircraft_status"],
                    "current_airport_id": row["aircraft_current_airport_id"],
                    "current_airport": None if row["aircraft_current_airport_id"] is None else {
                        "id": row["aircraft_current_airport_id"],
                        "iata_code": row["aircraft_current_airport_iata"],
                        "city": row["aircraft_current_airport_city"],
                    },
                },
                crew=[], crew_ids=[],
                crew_stats={k: row[k] for k in ("pilots", "pilots_required", "attendants", "attendants_required")},
            )
            cards[row["id"]] = rec
        if row["crew_member_id"] is not None:
            rec["crew_ids"].append(row["crew_member_id"])
            rec["crew"].append({
                "id": row["crew_member_id"], "full_name": row["crew_name"],
                "position": row["crew_position"],
            })
    return list(cards.values())


def create_flight(
    conn: pyodbc.Connection, flight_number: str,
    dep_id: int, arr_id: int, type_id: int, dep_time: datetime, arr_time: datetime,
) -> dict:
    if dep_id == arr_id:
        raise ValueError("BR-1: Аэропорты вылета и прилета должны различаться.")
    if arr_time <= dep_time:
        raise ValueError("BR-2: Время прилета должно быть позже времени вылета.")
    now_msk = datetime.now(timezone(timedelta(hours=3))).replace(tzinfo=None)
    if dep_time < now_msk:
        raise ValueError("BR-2: Время вылета нового рейса не может быть в прошлом (МСК).")
    with _tx(conn) as cur:
        dep_ok = cur.execute("SELECT 1 FROM dbo.Airports WHERE id = ?", dep_id).fetchone()
        arr_ok = cur.execute("SELECT 1 FROM dbo.Airports WHERE id = ?", arr_id).fetchone()
        type_ok = cur.execute("SELECT 1 FROM dbo.AircraftTypes WHERE id = ?", type_id).fetchone()
        if not (dep_ok and arr_ok and type_ok):
            raise KeyError("Указан несуществующий аэропорт или тип ВС.")
        cur.execute(
            """INSERT dbo.Flights (flight_number, departure_airport_id, arrival_airport_id,
                                   aircraft_type_id, scheduled_departure, scheduled_arrival, status)
               VALUES (?, ?, ?, ?, ?, ?, N'Запланирован')""",
            flight_number, dep_id, arr_id, type_id, dep_time, arr_time,
        )
    return {"success": True}


def update_flight(
    conn: pyodbc.Connection, flight_id: int,
    status: str | None, dep_time: datetime | None, arr_time: datetime | None, reason: str | None,
    actual_dep: datetime | None = None, actual_arr: datetime | None = None,
) -> dict:
    return _execute(
        conn, "EXEC dbo.UpdateFlight ?, ?, ?, ?, ?, ?, ?",
        flight_id, status, dep_time, arr_time, reason, actual_dep, actual_arr,
    )


_PREFLIGHT_LABELS = (
    ("fuselage_ok", "фюзеляж"),
    ("wings_ok", "крылья и оперение"),
    ("landing_gear_ok", "шасси"),
    ("engines_ok", "двигатели"),
    ("hydraulics_ok", "гидравлическая система"),
    ("lighting_ok", "светотехническое оборудование"),
)
_PREFLIGHT_ITEMS = tuple(k for k, _ in _PREFLIGHT_LABELS)


def _format_preflight(row: dict) -> dict:
    row["is_passed"] = bool(row["is_passed"])
    row["is_legacy"] = row["fuselage_ok"] is None
    for k in _PREFLIGHT_ITEMS:
        if row[k] is not None:
            row[k] = bool(row[k])
    return row


def list_preflight_checks(conn: pyodbc.Connection) -> list[dict]:
    return [
        _format_preflight(r)
        for r in _execute(conn, "SELECT * FROM dbo.v_PreflightChecks ORDER BY checked_at DESC, id DESC")
    ]


def get_preflight_check(conn: pyodbc.Connection, check_id: int) -> dict:
    row = _read_one(conn, "SELECT * FROM dbo.v_PreflightChecks WHERE id = ?", check_id)
    if not row:
        raise KeyError("Анкета предполётного осмотра не найдена.")
    return _format_preflight(row)


def create_preflight_check(
    conn: pyodbc.Connection, flight_id: int, user_id: int, user_airport_id: int | None,
    fuselage_ok: bool, wings_ok: bool, landing_gear_ok: bool,
    engines_ok: bool, hydraulics_ok: bool, lighting_ok: bool,
    comment: str | None = None, malfunction_severity: str | None = None,
) -> dict:
    item_vals = {
        "fuselage_ok": fuselage_ok, "wings_ok": wings_ok,
        "landing_gear_ok": landing_gear_ok, "engines_ok": engines_ok,
        "hydraulics_ok": hydraulics_ok, "lighting_ok": lighting_ok,
    }
    failed_names = [label for key, label in _PREFLIGHT_LABELS if not item_vals[key]]
    all_ok = not failed_names
    clean_comment = (comment or "").strip() or None
    if not all_ok:
        if not malfunction_severity:
            raise ValueError("При наличии неисправных пунктов выберите критичность неисправности.")
        if not clean_comment:
            raise ValueError("При наличии неисправных пунктов необходимо заполнить комментарий.")

    with _tx(conn, lock=True) as cur:
        row = cur.execute(
            """SELECT flight_number, status, departure_airport_id, aircraft_id, aircraft_status,
                      preflight_check_passed, has_earlier_scheduled_flight, departure_iata,
                      aircraft_current_airport_id, aircraft_current_airport_iata
               FROM dbo.v_FlightRoutes WHERE id = ?""",
            flight_id,
        ).fetchone()
        if not row:
            raise KeyError("Рейс не найден.")
        if user_airport_id is not None and row.departure_airport_id != user_airport_id:
            raise PermissionError("Предполётный осмотр можно регистрировать только для рейсов своего аэропорта.")
        if row.status != "Запланирован":
            raise ValueError("Предполётный осмотр доступен только для запланированного рейса.")
        if row.preflight_check_passed:
            raise ValueError("Для этого рейса предполётный осмотр уже пройден.")
        if row.aircraft_id is None:
            raise ValueError("Перед проведением предполётного осмотра назначьте самолёт на рейс.")
        if row.aircraft_current_airport_id is None:
            raise ValueError("Нельзя провести предполётный осмотр: самолёт находится в полёте.")
        if row.aircraft_current_airport_id != row.departure_airport_id:
            raise ValueError(
                f"Нельзя провести предполётный осмотр: самолёт находится в аэропорту {row.aircraft_current_airport_iata}, а вылет запланирован из {row.departure_iata}."
            )
        if row.has_earlier_scheduled_flight:
            raise ValueError("Предполётный осмотр доступен только для ближайшего запланированного рейса данного самолёта.")
        if row.aircraft_status != "Готов к вылету":
            raise ValueError("Нельзя провести предполётный осмотр: самолёт неисправен.")

        is_passed = all_ok or malfunction_severity == "Некритическая"
        malfunction_id = None
        if not all_ok:
            prefix = f"Предполётный осмотр {row.flight_number}. Неисправные элементы — {', '.join(failed_names)}. "
            malf_desc = f"{prefix}{clean_comment}"
            if len(malf_desc) > 500:
                max_len = 500 - len(prefix)
                raise ValueError(
                    f"Слишком длинный комментарий: описание неисправности превышает 500 символов (максимум {max_len} символов)."
                )
            malf_row = cur.execute(
                "DECLARE @malf_id int; EXEC dbo.CreateMalfunction ?, ?, ?, @new_id = @malf_id OUTPUT; SELECT @malf_id;",
                row.aircraft_id, malfunction_severity, malf_desc,
            ).fetchone()
            malfunction_id = int(malf_row[0])

        inserted = cur.execute(
            """INSERT dbo.PreflightChecks (
                   flight_id, aircraft_id, checked_by,
                   fuselage_ok, wings_ok, landing_gear_ok, engines_ok, hydraulics_ok, lighting_ok,
                   is_passed, malfunction_id, comment
               )
               OUTPUT INSERTED.id
               VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
            flight_id, row.aircraft_id, user_id,
            int(fuselage_ok), int(wings_ok), int(landing_gear_ok),
            int(engines_ok), int(hydraulics_ok), int(lighting_ok),
            int(is_passed), malfunction_id, clean_comment,
        ).fetchone()
        check_id = int(inserted[0])

        if is_passed:
            cur.execute(
                "UPDATE dbo.Flights SET preflight_check_id = ?, needs_aircraft_replacement = 0 WHERE id = ?",
                check_id, flight_id,
            )
        else:
            cur.execute("UPDATE dbo.Flights SET preflight_check_id = ? WHERE id = ?", check_id, flight_id)
    return {"success": True, "id": check_id, "is_passed": is_passed, "malfunction_id": malfunction_id}


def confirm_ground_service(conn: pyodbc.Connection, flight_id: int, user_id: int, completed: bool) -> dict:
    return _execute(conn, "EXEC dbo.ConfirmGroundService ?, ?, ?", flight_id, user_id, 1 if completed else 0)


def get_available_aircrafts(conn: pyodbc.Connection, flight_id: int) -> list[dict]:
    if not _read_one(conn, "SELECT id FROM dbo.Flights WHERE id = ?", flight_id):
        raise KeyError("Рейс не найден.")
    return _execute(conn, """
        SELECT a.id, a.tail_number, a.aircraft_type_id, a.current_airport_id, a.status,
               ap.iata_code AS current_airport_iata, ap.city AS current_airport_city
        FROM dbo.fn_AircraftAvailability(?, NULL, NULL) a
        LEFT JOIN dbo.Airports ap ON ap.id = a.current_airport_id
        WHERE a.type_ok = 1 AND a.ready = 1 AND a.busy = 0
        ORDER BY a.tail_number
    """, flight_id)


def assign_aircraft(conn: pyodbc.Connection, flight_id: int, aircraft_id: int) -> dict:
    return _execute(conn, "EXEC dbo.AssignAircraft ?, ?", flight_id, aircraft_id)


def get_available_crew(conn: pyodbc.Connection, flight_id: int) -> list[dict]:
    if not _read_one(conn, "SELECT id FROM dbo.Flights WHERE id = ?", flight_id):
        raise KeyError("Рейс не найден.")
    return _execute(conn, """
        SELECT id, full_name, position
        FROM dbo.fn_CrewAvailability(?, NULL, NULL)
        WHERE qualified = 1 AND busy = 0
        ORDER BY position, full_name
    """, flight_id)


def assign_crew(conn: pyodbc.Connection, flight_id: int, crew_ids: list[int]) -> dict:
    return _execute(conn, "EXEC dbo.AssignCrew ?, ?", flight_id, json.dumps(crew_ids))


# --- Авиапарк ---
def list_aircrafts(conn: pyodbc.Connection) -> list[dict]:
    rows = _execute(conn, "SELECT * FROM dbo.v_AircraftFleet WHERE status <> N'Списан' ORDER BY id DESC")
    return [{
        **{k: r[k] for k in _AIRCRAFT_KEYS},
        "aircraft_type": {"id": r["aircraft_type_id"], "name": r["type_name"]},
        "current_airport": None if r["current_airport_id"] is None else {
            "id": r["current_airport_id"],
            "iata_code": r["current_airport_iata"],
            "name": r["current_airport_name"],
            "city": r["current_airport_city"],
        },
    } for r in rows]


# --- Экипажи ---
def list_crew(conn: pyodbc.Connection) -> list[dict]:
    members = _execute(
        conn, "SELECT id, full_name, position FROM dbo.CrewMembers ORDER BY id DESC"
    )
    quals: dict[int, list[dict]] = {}
    for r in _execute(conn, "SELECT * FROM dbo.v_CrewQualifications ORDER BY crew_member_id, type_id"):
        quals.setdefault(r["crew_member_id"], []).append(r)
    for m in members:
        mq = quals.get(m["id"], [])
        m["qualifications"] = [q["type_id"] for q in mq]
        m["qualification_names"] = [q["name"] for q in mq]
    return members


# --- Технический контроль (неисправности и предполётные осмотры) ---
def get_technical_control_data(conn: pyodbc.Connection) -> dict:
    malfunctions = _execute(conn, "SELECT * FROM dbo.v_Malfunctions ORDER BY id DESC")
    for row in malfunctions:
        row["aircraft"] = {"id": row["aircraft_id"], "tail_number": row["tail_number"]}
    return {
        "malfunctions": malfunctions,
        "preflight_checks": list_preflight_checks(conn),
    }


def create_malfunction(
    conn: pyodbc.Connection, aircraft_id: int, severity: str, desc: str,
    user_airport_id: int | None = None,
) -> dict:
    if user_airport_id is not None:
        ac = _read_one(
            conn, "SELECT current_airport_id FROM dbo.Aircrafts WHERE id = ? AND status <> N'Списан'", aircraft_id
        )
        if not ac:
            raise KeyError("Воздушное судно не найдено.")
        if ac["current_airport_id"] is None:
            raise ValueError("Нельзя зарегистрировать неисправность: самолёт находится в полёте.")
        if ac["current_airport_id"] != user_airport_id:
            raise PermissionError("Регистрировать неисправности можно только для самолётов, находящихся в вашем аэропорту.")
    return _execute(conn, "EXEC dbo.CreateMalfunction ?, ?, ?", aircraft_id, severity, desc)


def resolve_malfunction(
    conn: pyodbc.Connection, malf_id: int, resolved_at: datetime,
    resolution_description: str, resolution_doc_number: str,
    user_id: int, user_airport_id: int | None = None,
) -> dict:
    return _execute(
        conn, "EXEC dbo.ResolveMalfunction ?, ?, ?, ?, ?, ?",
        malf_id, resolved_at, resolution_description, resolution_doc_number, user_id, user_airport_id,
    )


# --- Исполнители, услуги, договоры, фиксированные тарифы ---
def list_contractors(conn: pyodbc.Connection) -> list[dict]:
    return _execute(conn, """
        SELECT c.id, c.name, c.inn, c.contact_info,
               (SELECT COUNT(*) FROM dbo.Contracts ct WHERE ct.contractor_id = c.id) AS contracts_count
        FROM dbo.Contractors c ORDER BY c.name
    """)


def save_contractor(
    conn: pyodbc.Connection, contractor_id: int | None,
    name: str, inn: str, contact_info: str | None,
) -> dict:
    with _tx(conn, lock=True) as cur:
        dup = cur.execute(
            "SELECT 1 FROM dbo.Contractors WHERE inn = ? AND (? IS NULL OR id <> ?)", inn, contractor_id, contractor_id
        ).fetchone()
        if dup:
            raise ValueError("Исполнитель с таким ИНН уже зарегистрирован.")
        if contractor_id is None:
            cur.execute(
                "INSERT dbo.Contractors (name, inn, contact_info) VALUES (?, ?, ?)",
                name, inn, contact_info,
            )
        else:
            if not cur.execute("SELECT 1 FROM dbo.Contractors WHERE id = ?", contractor_id).fetchone():
                raise KeyError("Исполнитель не найден.")
            cur.execute(
                "UPDATE dbo.Contractors SET name = ?, inn = ?, contact_info = ? WHERE id = ?",
                name, inn, contact_info, contractor_id,
            )
    return {"success": True}


def delete_contractor(conn: pyodbc.Connection, contractor_id: int) -> dict:
    with _tx(conn, lock=True) as cur:
        if not cur.execute("SELECT 1 FROM dbo.Contractors WHERE id = ?", contractor_id).fetchone():
            raise KeyError("Исполнитель не найден.")
        if cur.execute("SELECT 1 FROM dbo.Contracts WHERE contractor_id = ?", contractor_id).fetchone():
            raise ValueError("Нельзя удалить исполнителя, с которым заключены договоры.")
        cur.execute("DELETE FROM dbo.Contractors WHERE id = ?", contractor_id)
    return {"success": True}


def list_services(conn: pyodbc.Connection) -> list[dict]:
    return _execute(conn, "SELECT id, name, unit FROM dbo.Services ORDER BY name")


def list_contracts(conn: pyodbc.Connection) -> list[dict]:
    return _as_bool(_execute(conn, "SELECT * FROM dbo.v_Contracts ORDER BY id DESC"), "can_edit_or_delete")


def get_contract_card(conn: pyodbc.Connection, contract_id: int) -> dict:
    contract = _read_one(conn, "SELECT * FROM dbo.v_Contracts WHERE id = ?", contract_id)
    if not contract:
        raise KeyError("Договор не найден.")
    contract["can_edit_or_delete"] = bool(contract["can_edit_or_delete"])
    tariffs = _execute(conn, "SELECT * FROM dbo.v_ContractServices WHERE contract_id = ? ORDER BY service_name", contract_id)
    return {"contract": contract, "tariffs": tariffs}


def save_contract(
    conn: pyodbc.Connection, contract_id: int | None, contract_number: str,
    contractor_id: int, airport_id: int, start_date: date, end_date: date, notes: str | None,
) -> dict:
    return _execute(
        conn, "EXEC dbo.SaveContract ?, ?, ?, ?, ?, ?, ?",
        contract_id, contract_number, contractor_id, airport_id, start_date, end_date, notes,
    )


def _check_contract_editable(cur: pyodbc.Cursor, contract_id: int):
    editable = cur.execute("SELECT can_edit_or_delete FROM dbo.v_Contracts WHERE id = ?", contract_id).fetchval()
    if editable is None:
        raise KeyError("Договор не найден.")
    if not editable:
        raise ValueError("По договору уже есть заявки или счета. Удалить договор или изменить тарифы нельзя.")


def delete_contract(conn: pyodbc.Connection, contract_id: int) -> dict:
    with _tx(conn, lock=True) as cur:
        _check_contract_editable(cur, contract_id)
        cur.execute("DELETE FROM dbo.Contracts WHERE id = ?", contract_id)
    return {"success": True}


def add_contract_tariff(conn: pyodbc.Connection, contract_id: int, service_id: int, price: Decimal) -> dict:
    with _tx(conn, lock=True) as cur:
        _check_contract_editable(cur, contract_id)
        if not cur.execute("SELECT 1 FROM dbo.Services WHERE id = ?", service_id).fetchone():
            raise KeyError("Услуга не найдена.")
        if cur.execute(
            "SELECT 1 FROM dbo.ContractServices WHERE contract_id = ? AND service_id = ?", contract_id, service_id
        ).fetchone():
            raise ValueError("Эта услуга уже включена в договор.")
        cur.execute(
            "INSERT dbo.ContractServices (contract_id, service_id, price) VALUES (?, ?, ?)",
            contract_id, service_id, price,
        )
    return {"success": True}


def delete_contract_tariff(conn: pyodbc.Connection, tariff_id: int) -> dict:
    with _tx(conn, lock=True) as cur:
        contract_id = cur.execute("SELECT contract_id FROM dbo.ContractServices WHERE id = ?", tariff_id).fetchval()
        if contract_id is None:
            raise KeyError("Тариф не найден.")
        _check_contract_editable(cur, contract_id)
        cur.execute("DELETE FROM dbo.ContractServices WHERE id = ?", tariff_id)
    return {"success": True}


def get_available_contract_services(
    conn: pyodbc.Connection, airport_id: int, service_date: date,
) -> list[dict]:
    return _execute(conn, """
        SELECT cs.id AS tariff_id, cs.contract_id, c.contract_number,
               c.contractor_id, ct.name AS contractor_name,
               cs.service_id, s.name AS service_name, s.unit AS service_unit,
               cs.price
        FROM dbo.ContractServices cs
        JOIN dbo.Contracts c ON c.id = cs.contract_id
        JOIN dbo.Contractors ct ON ct.id = c.contractor_id
        JOIN dbo.Services s ON s.id = cs.service_id
        WHERE c.airport_id = ?
          AND ? BETWEEN c.start_date AND c.end_date
        ORDER BY ct.name, c.contract_number, s.name
    """, airport_id, service_date)


# --- Заявки на наземное обслуживание и приёмка ---
def list_service_orders(conn: pyodbc.Connection, flight_id: int | None = None) -> list[dict]:
    where = "WHERE flight_id = ?" if flight_id is not None else ""
    params = (flight_id,) if flight_id is not None else ()
    return _as_bool(
        _execute(conn, f"SELECT * FROM dbo.v_ServiceOrders {where} ORDER BY id DESC", *params),
        "locked_by_invoice", "flight_preflight_passed",
    )


def get_order_header(conn: pyodbc.Connection, order_id: int) -> dict:
    order = _read_one(conn, "SELECT * FROM dbo.v_ServiceOrders WHERE id = ?", order_id)
    if not order:
        raise KeyError("Заявка не найдена.")
    order["locked_by_invoice"] = bool(order["locked_by_invoice"])
    order["flight_preflight_passed"] = bool(order["flight_preflight_passed"])
    return order


def get_order_card(conn: pyodbc.Connection, order_id: int) -> dict:
    order = get_order_header(conn, order_id)
    return {
        "order": order,
        "items": _execute(conn, "SELECT * FROM dbo.v_ServiceOrderItems WHERE order_id = ? ORDER BY id", order_id),
    }


def create_service_orders(
    conn: pyodbc.Connection, flight_id: int, planned_date: date,
    notes: str | None, items: list[dict], user_id: int,
) -> list[str]:
    by_contract = {}
    for item in items:
        by_contract.setdefault(item["contract_id"], []).append(item)

    # Все заявки из одной формы сохраняются вместе.
    numbers = []
    with _tx(conn, lock=True) as cur:
        for contract_id, services in by_contract.items():
            cur.execute("EXEC dbo.CreateServiceOrder ?, ?, ?, ?, ?, ?",
                        flight_id, contract_id, planned_date, notes, json.dumps(services), user_id)
            numbers.append(cur.fetchone().order_number)
    return numbers


def perform_service_order(conn: pyodbc.Connection, order_id: int, user_id: int) -> dict:
    with _tx(conn, lock=True) as cur:
        row = cur.execute(
            """SELECT status, is_arrival, flight_status,
                      aircraft_id, flight_aircraft_id, flight_preflight_passed
               FROM dbo.v_ServiceOrders WHERE id = ?""",
            order_id,
        ).fetchone()
        if not row:
            raise KeyError("Заявка не найдена.")
        if row.status != "Оформлена":
            raise ValueError("Подтвердить выполнение можно только для заявки в статусе «Оформлена».")
        if row.is_arrival:
            if row.flight_status != "Завершен":
                raise ValueError("Подтвердить выполнение услуг в аэропорту прибытия можно только после завершения рейса.")
        else:
            if row.flight_status != "Запланирован":
                raise ValueError("Подтвердить выполнение услуг в аэропорту отправления можно только до вылета рейса.")
            if row.aircraft_id != row.flight_aircraft_id:
                raise ValueError("Нельзя подтвердить выполнение заявки, оформленной на ранее назначенный самолёт.")
            if not row.flight_preflight_passed:
                raise ValueError("Подтвердить выполнение услуг в аэропорту отправления можно только после прохождения предполётного осмотра.")
        cur.execute(
            """UPDATE dbo.ServiceOrders
               SET status = N'Выполнена',
                   performed_at = DATEADD(hour, 3, SYSUTCDATETIME()),
                   performed_by = ?
               WHERE id = ?""",
            user_id, order_id,
        )
    return {"success": True}


def cancel_service_order(conn: pyodbc.Connection, order_id: int, reason: str | None) -> dict:
    clean_reason = (reason or "").strip() or "Отменена специалистом"
    with _tx(conn, lock=True) as cur:
        status = cur.execute("SELECT status FROM dbo.ServiceOrders WHERE id = ?", order_id).fetchval()
        if status is None:
            raise KeyError("Заявка не найдена.")
        if status != "Оформлена":
            raise ValueError("Отменить можно только заявку в статусе «Оформлена».")
        cur.execute("UPDATE dbo.ServiceOrders SET status = N'Отменена', cancel_reason = ? WHERE id = ?", clean_reason, order_id)
    return {"success": True}


def accept_service_order(
    conn: pyodbc.Connection, order_id: int, acceptance_doc_number: str,
    items: list[dict], user_id: int,
) -> dict:
    return _execute(
        conn, "EXEC dbo.AcceptServiceOrder ?, ?, ?, ?",
        order_id, acceptance_doc_number, json.dumps(items), user_id,
    )


def correct_order_acceptance(
    conn: pyodbc.Connection, order_id: int, item_id: int,
    actual_qty: Decimal, correction_reason: str, user_id: int,
) -> dict:
    return _execute(
        conn, "EXEC dbo.CorrectOrderAcceptance ?, ?, ?, ?, ?",
        order_id, item_id, actual_qty, correction_reason, user_id,
    )


# --- Счета и сверка ---
def list_invoices(conn: pyodbc.Connection) -> list[dict]:
    return _as_bool(_execute(conn, "SELECT * FROM dbo.v_Invoices ORDER BY id DESC"), "has_discrepancies")


def get_invoice_card(conn: pyodbc.Connection, invoice_id: int) -> dict:
    invoice = _read_one(conn, "SELECT * FROM dbo.v_Invoices WHERE id = ?", invoice_id)
    if not invoice:
        raise KeyError("Счёт не найден.")
    invoice["has_discrepancies"] = bool(invoice["has_discrepancies"])

    reconciliation = _execute(conn, "SELECT * FROM dbo.fn_ReconcileInvoice(?) ORDER BY service_name", invoice_id)

    orders = _execute(conn, """
        SELECT id, order_number, flight_number,
               acceptance_doc_number, performed_at, actual_total
        FROM dbo.v_ServiceOrders
        WHERE contract_id = ? AND status = N'Завершена' AND CAST(performed_at AS date) BETWEEN ? AND ?
        ORDER BY performed_at, id
    """, invoice["contract_id"], invoice["period_start"], invoice["period_end"])

    return {"invoice": invoice, "reconciliation": reconciliation, "source_orders": orders}


def create_invoice(
    conn: pyodbc.Connection, invoice_number: str, invoice_date: date, contract_id: int,
    period_start: date, period_end: date, notes: str | None, items: list[dict], user_id: int,
) -> dict:
    rows = _execute(
        conn, "EXEC dbo.CreateInvoice ?, ?, ?, ?, ?, ?, ?, ?",
        invoice_number, invoice_date, contract_id, period_start, period_end, notes, json.dumps(items), user_id,
    )
    return rows[0] if rows else {"success": True}


def review_invoice(
    conn: pyodbc.Connection, invoice_id: int, decision: str, rejection_reason: str | None, user_id: int,
) -> dict:
    return _execute(conn, "EXEC dbo.ReviewInvoice ?, ?, ?, ?", invoice_id, decision, rejection_reason, user_id)


# --- Три финансовых отчёта ---
def _check_period(date_from: date, date_to: date):
    if date_to < date_from:
        raise ValueError("Дата окончания периода не может быть раньше даты начала.")


def report_ground_expenses(conn: pyodbc.Connection, date_from: date, date_to: date) -> list[dict]:
    _check_period(date_from, date_to)
    return _execute(conn, """
        SELECT o.flight_id, o.flight_number,
               o.flight_dep_iata AS departure_iata, dep.city AS departure_city,
               o.flight_arr_iata AS arrival_iata, arr.city AS arrival_city,
               o.scheduled_departure, o.flight_status,
               COUNT(*) AS orders_count,
               CAST(SUM(o.planned_total) AS DECIMAL(12,2)) AS planned_total,
               CAST(SUM(o.actual_total) AS DECIMAL(12,2)) AS actual_total,
               CAST(SUM(o.actual_total - o.planned_total) AS DECIMAL(12,2)) AS deviation
        FROM dbo.v_ServiceOrders o
        JOIN dbo.Flights f ON f.id = o.flight_id
        JOIN dbo.Airports dep ON dep.id = f.departure_airport_id
        JOIN dbo.Airports arr ON arr.id = f.arrival_airport_id
        WHERE o.status = N'Завершена'
          AND CAST(o.performed_at AS date) BETWEEN ? AND ?
        GROUP BY o.flight_id, o.flight_number, o.flight_dep_iata, dep.city,
                 o.flight_arr_iata, arr.city, o.scheduled_departure, o.flight_status
        ORDER BY o.scheduled_departure DESC, o.flight_id DESC
    """, date_from, date_to)


def report_contractor_expenses(conn: pyodbc.Connection, date_from: date, date_to: date) -> list[dict]:
    _check_period(date_from, date_to)
    return _execute(conn, """
        SELECT contractor_id, contractor_name,
               COUNT(*) AS orders_count,
               COUNT(DISTINCT contract_id) AS contracts_count,
               CAST(SUM(actual_total) AS DECIMAL(12,2)) AS actual_total
        FROM dbo.v_ServiceOrders
        WHERE status = N'Завершена' AND CAST(performed_at AS date) BETWEEN ? AND ?
        GROUP BY contractor_id, contractor_name
        ORDER BY actual_total DESC, contractor_name
    """, date_from, date_to)


def report_invoice_discrepancies(conn: pyodbc.Connection, date_from: date, date_to: date) -> list[dict]:
    _check_period(date_from, date_to)
    rows = _execute(conn, """
        SELECT id AS invoice_id, invoice_number, invoice_date,
               contractor_id, contractor_name,
               contract_id, contract_number, airport_iata,
               period_start, period_end, status,
               expected_total, billed_total, diff_total,
               has_discrepancies, rejection_reason
        FROM dbo.v_Invoices
        WHERE period_start <= ? AND period_end >= ?
        ORDER BY invoice_date DESC, id DESC
    """, date_to, date_from)
    return _as_bool(rows, "has_discrepancies")
