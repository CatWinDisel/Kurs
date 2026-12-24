import { api, state } from "./api.js";
import {
  get, reasonForm, escapeHtml, airportOptions, refresh, showSuccess, showAppError, fmtDate, nowMskInput,
  hideError, hideModal, showError, showModal, orderStatusBadge,
} from "./utils.js";
import { openOrderCreateModal, openOrderCard } from "./orders.js";
import { openMalfunctionForm, openPreflightCheckModal, viewPreflightCheck } from "./tech-control.js";

function groundBadgeClass(status) {
  if (status === "Завершено") return "bg-success";
  if (status === "Выполнено") return "bg-primary";
  if (status === "В процессе") return "bg-warning text-dark";
  return "bg-secondary";
}

function stepDotClass(tone) {
  if (tone === "done") return "bg-success";
  if (tone === "danger") return "bg-danger";
  if (tone === "progress") return "bg-warning";
  return "bg-secondary bg-opacity-50";
}

function actualTimeForm(label, actionText, save) {
  const actions = get("fc-actions");
  const buttons = [...actions.children];
  const form = document.createElement("form");
  form.className = "flex-grow-1";
  form.innerHTML = `
    <div class="d-flex flex-wrap align-items-end gap-2">
      <div>
        <label class="form-label small mb-1">${label}</label>
        <input type="datetime-local" class="form-control form-control-sm" value="${nowMskInput()}" required>
      </div>
      <button class="btn btn-success btn-sm" type="submit">${actionText}</button>
      <button class="btn btn-outline-secondary btn-sm" type="button">Назад</button>
    </div>
    <div class="text-danger small mt-2" role="alert"></div>`;
  actions.replaceChildren(form);
  const input = form.querySelector("input");
  const error = form.querySelector("[role=alert]");
  input.focus();
  form.querySelector("[type=button]").onclick = () => actions.replaceChildren(...buttons);
  form.onsubmit = async (e) => {
    e.preventDefault();
    error.textContent = "";
    for (const el of form.elements) el.disabled = true;
    try {
      await save(input.value);
    } catch (err) {
      error.textContent = err.message;
      for (const el of form.elements) el.disabled = false;
    }
  };
}

export function fillFlightSelects() {
  const apHtml = airportOptions(state.refs.airports);
  get("ff-dep").innerHTML = apHtml;
  get("ff-arr").innerHTML = apHtml;

  get("ff-type").innerHTML = state.refs.aircraft_types
    .map((t) => `<option value="${t.id}">${escapeHtml(t.name)}</option>`)
    .join("");
}

export async function loadFlights() {
  state.flights = await api("/api/flights");
  renderFlights();
}

function renderFlights() {
  const q = get("filter-flight-q").value.trim().toLowerCase();

  const filtered = state.flights.filter((f) => {
    const searchStr = `${f.flight_number} ${f.departure_airport.iata_code} ${f.departure_airport.city} ${f.arrival_airport.iata_code} ${f.arrival_airport.city}`.toLowerCase();
    return searchStr.includes(q);
  });

  const tbody = get("flights-tbody");
  if (!filtered.length) {
    tbody.innerHTML = `<tr><td colspan="7" class="text-center text-muted py-3">Рейсы не найдены</td></tr>`;
    return;
  }

  tbody.innerHTML = filtered.map((f) => {
    const badges = [];
    if (f.needs_aircraft_replacement) badges.push(`<span class="badge bg-danger">Замена самолета</span>`);

    const prepBadges = [];
    if (f.preflight_check_passed) {
      prepBadges.push(f.preflight_malfunction_id
        ? `<span class="badge bg-warning text-dark">Осмотр: Пройден с замечаниями</span>`
        : `<span class="badge bg-success">Осмотр: Пройден</span>`);
    } else if (f.preflight_check_id) {
      prepBadges.push(`<span class="badge bg-danger">Осмотр: Не пройден</span>`);
    } else if (f.status === "Запланирован") {
      prepBadges.push(`<span class="badge bg-secondary">Осмотр не проведён</span>`);
    }
    prepBadges.push(`<span class="badge ${groundBadgeClass(f.ground_service_status)}">НО: ${escapeHtml(f.ground_service_status)}</span>`);

    return `
      <tr class="${badges.length ? "table-danger" : ""}" style="cursor: pointer;" data-flight-id="${f.id}">
        <td class="fw-bold">${escapeHtml(f.flight_number)}</td>
        <td>${escapeHtml(f.departure_airport.iata_code)} → ${escapeHtml(f.arrival_airport.iata_code)}</td>
        <td>
          ${fmtDate(f.scheduled_departure)}
          ${f.actual_departure ? `<br><small class="text-success">Факт: ${fmtDate(f.actual_departure)}</small>` : ""}
        </td>
        <td>
          ${fmtDate(f.scheduled_arrival)}
          ${f.actual_arrival ? `<br><small class="text-success">Факт: ${fmtDate(f.actual_arrival)}</small>` : ""}
        </td>
        <td>
          ${escapeHtml(f.aircraft_type.name)}<br>
          <small class="text-muted">${f.aircraft ? escapeHtml(f.aircraft.tail_number) : "Борт не назначен"}</small>
        </td>
        <td><div class="d-flex flex-wrap gap-1">${prepBadges.join("")}</div></td>
        <td><span class="badge bg-secondary">${f.status}</span>${badges.length ? `<div>${badges.join(" ")}</div>` : ""}</td>
      </tr>`;
  }).join("");
}

function getFlight(flightId) {
  return state.flights.find((flight) => flight.id === flightId);
}

function stepItem(tone, title, metaHtml, actionHtml = "", extraHtml = "") {
  return `
    <li class="list-group-item py-2">
      <div class="d-flex align-items-start gap-2">
        <span class="rounded-circle flex-shrink-0 mt-1 ${stepDotClass(tone)}" style="width: 10px; height: 10px;"></span>
        <div class="flex-grow-1 min-w-0">
          <div class="d-flex align-items-center flex-wrap gap-2">
            <span class="fw-semibold small">${title}</span>
            ${actionHtml ? `<div class="ms-auto d-flex flex-wrap gap-1">${actionHtml}</div>` : ""}
          </div>
          ${metaHtml ? `<div class="small text-muted">${metaHtml}</div>` : ""}
          ${extraHtml}
        </div>
      </div>
    </li>`;
}

async function openFlightCard(flightId) {
  const f = getFlight(flightId);
  if (!f) return;

  const dispatcher = state.user.role_code === "dispatcher";
  const tech = state.user.role_code === "tech";
  const ground = state.user.role_code === "ground";
  const accountant = state.user.role_code === "accountant";
  const editable = f.status === "Запланирован";
  const departed = f.status === "Выполняется" || f.status === "Завершен";
  const finished = f.status === "Завершен";
  const canOpenOrder = ground || accountant;
  const showPreflightAuthor = dispatcher || tech;
  const showGroundAuthor = dispatcher || ground;
  const orders = ground && f.ground_orders_total ? await api(`/api/flights/${flightId}/orders`) : [];

  const stats = f.crew_stats;
  const crewReady = stats.pilots >= stats.pilots_required && stats.attendants >= stats.attendants_required;
  const aircraftReady = f.aircraft?.status === "Готов к вылету" && !f.needs_aircraft_replacement;
  const acAtDep = Boolean(f.aircraft && f.aircraft.current_airport_id === f.departure_airport_id);
  const canConfirmGround = Boolean(f.aircraft) && f.preflight_check_passed && f.ground_orders_departure > 0 && f.ground_orders_departure_pending === 0;
  const canStart = aircraftReady && acAtDep && crewReady && f.preflight_check_passed && f.ground_service_completed && !f.has_earlier_scheduled_flight;
  const canOrder = ground && f.aircraft && (editable || f.status === "Выполняется");

  function button(action, text, style = "outline-primary", disabled = false) {
    return `<button type="button" class="btn btn-sm btn-${style}" data-action="${action}" data-id="${f.id}" ${disabled ? "disabled" : ""}>${text}</button>`;
  }

  function renderOrderRows(arrival) {
    const group = orders.filter((o) => Boolean(o.is_arrival) === arrival);
    if (!group.length) return "";
    return `<div class="mt-2 d-flex flex-column gap-1">${group.map((o) => {
      const isPrevAircraft = !arrival && f.aircraft && o.aircraft_id !== f.aircraft.id;
      const showPerform = ground && o.status === "Оформлена" && (arrival ? finished : (editable && Boolean(f.aircraft) && !isPrevAircraft));
      const performDisabled = !arrival && !f.preflight_check_passed;
      const canAcceptNow = ground && o.status === "Выполнена" && (!arrival || finished);
      const timeLabel = o.accepted_at ? `прин. ${fmtDate(o.accepted_at)}` : o.performed_at ? `вып. ${fmtDate(o.performed_at)}` : "";
      const numHtml = canOpenOrder
        ? `<button type="button" class="btn btn-link btn-sm p-0 fw-bold text-decoration-none" data-fc-order-id="${o.id}">${escapeHtml(o.order_number)}</button>`
        : `<span class="fw-bold">${escapeHtml(o.order_number)}</span>`;
      return `
        <div class="border rounded bg-light px-2 py-1 d-flex align-items-center flex-wrap gap-2 small">
          ${numHtml}
          <span>${escapeHtml(o.contractor_name)}</span>
          <span class="text-muted">${escapeHtml(o.tail_number)}${isPrevAircraft ? " (пред. борт)" : ""}</span>
          ${timeLabel ? `<span class="text-muted">${timeLabel}</span>` : ""}
          <div class="ms-auto d-flex align-items-center flex-wrap gap-1">
            <span class="badge ${orderStatusBadge(o.status)}">${o.status}</span>
            ${showPerform ? `<button type="button" class="btn btn-outline-success btn-sm py-0" data-perform-order="${o.id}" ${performDisabled ? "disabled" : ""}>Подтвердить выполнение</button>` : ""}
            ${canAcceptNow ? `<button type="button" class="btn btn-outline-primary btn-sm py-0" data-fc-order-id="${o.id}">Приёмка</button>` : ""}
          </div>
        </div>`;
    }).join("")}</div>`;
  }

  // 1. Самолёт
  const acTone = aircraftReady ? "done" : (f.needs_aircraft_replacement || (f.aircraft && f.aircraft.status !== "Готов к вылету") ? "danger" : "pending");
  const acTitle = aircraftReady ? "Самолёт назначен" : f.aircraft ? "Требуется устранение неисправности или замена ВС" : "Самолёт не назначен";
  const acLoc = f.aircraft
    ? (f.aircraft.current_airport ? f.aircraft.current_airport.iata_code : "В полёте")
    : "";
  const acMeta = `${escapeHtml(f.aircraft_type.name)} · ${f.aircraft ? `${escapeHtml(f.aircraft.tail_number)} (${escapeHtml(f.aircraft.status)} · ${escapeHtml(acLoc)})` : "борт не выбран"}`;
  const acAction = editable && dispatcher && !f.preflight_check_passed && !f.ground_orders_open && !f.ground_service_completed
    ? button("assign-aircraft", f.aircraft ? "Заменить самолёт" : "Назначить самолёт") : "";

  // 2. Экипаж
  const crewTone = crewReady ? "done" : "pending";
  const crewTitle = crewReady ? "Экипаж сформирован" : "Экипаж не укомплектован";
  const crewMeta = dispatcher
    ? `Пилоты ${stats.pilots}/${stats.pilots_required} · Бортпроводники ${stats.attendants}/${stats.attendants_required}`
    : "";
  const crewExtra = dispatcher && f.crew.length
    ? `<div class="row g-1 mt-1 small">${f.crew.map((c) => `<div class="col-md-6">${escapeHtml(c.full_name)} <span class="text-muted">· ${escapeHtml(c.position)}</span></div>`).join("")}</div>`
    : "";
  const crewAction = editable && dispatcher
    ? button("assign-crew", f.crew.length ? "Изменить состав" : "Назначить экипаж") : "";

  // 3. Предполётный осмотр
  const pfPassed = f.preflight_check_passed;
  const pfRemarks = pfPassed && Boolean(f.preflight_malfunction_id);
  const pfFailed = !pfPassed && Boolean(f.preflight_check_id);
  const preflightTone = pfPassed
    ? (pfRemarks ? "progress" : "done")
    : (pfFailed || (f.aircraft && f.aircraft.status !== "Готов к вылету") ? "danger" : "pending");
  const preflightTitle = pfPassed
    ? (pfRemarks ? "Предполётный осмотр · Пройден с замечаниями" : "Предполётный осмотр · Пройден")
    : pfFailed
      ? "Предполётный осмотр · Не пройден"
      : "Предполётный осмотр · Не проведён";
  let preflightMeta = "Ожидается назначение самолёта";
  if (pfPassed || pfFailed) {
    preflightMeta = showPreflightAuthor && f.preflight_check_by_name
      ? `${escapeHtml(f.preflight_check_by_name)} · ${fmtDate(f.preflight_check_at)}`
      : fmtDate(f.preflight_check_at);
  } else if (departed) {
    preflightMeta = "Сведения отсутствуют";
  } else if (f.aircraft) {
    if (f.aircraft.status !== "Готов к вылету") {
      preflightMeta = `Борт ${escapeHtml(f.aircraft.tail_number)} (${escapeHtml(f.aircraft.status)})`;
    } else if (!acAtDep) {
      const where = f.aircraft.current_airport ? `находится в ${escapeHtml(f.aircraft.current_airport.iata_code)}` : "в полёте";
      preflightMeta = `Борт ${escapeHtml(f.aircraft.tail_number)} ${where} (вылет из ${escapeHtml(f.departure_airport.iata_code)})`;
    } else if (f.has_earlier_scheduled_flight) {
      preflightMeta = `Доступен только для ближайшего запланированного рейса борта ${escapeHtml(f.aircraft.tail_number)}`;
    } else {
      preflightMeta = `Ожидается осмотр борта ${escapeHtml(f.aircraft.tail_number)}`;
    }
  }
  const preflightActions = [];
  if (tech) {
    if (f.preflight_check_id) {
      preflightActions.push(button("preflight-view", "Просмотреть анкету", "outline-secondary"));
    }
    if (editable && f.aircraft) {
      if (!pfPassed && f.aircraft.status === "Готов к вылету") {
        preflightActions.push(button("preflight-check", "Провести осмотр", "success", !acAtDep || f.has_earlier_scheduled_flight));
      }
      if (acAtDep) {
        preflightActions.push(button("report-malfunction", "Обнаружена неисправность", "outline-danger"));
      }
    }
  }

  // 4. Заявки аэропорта отправления
  const depOrdersTone = f.ground_orders_departure > 0 && f.ground_orders_departure_pending === 0
    ? "done" : f.ground_orders_departure > 0 ? "progress" : "pending";
  const depOrdersMeta = f.ground_orders_departure > 0
    ? (f.ground_orders_departure_pending > 0 ? `Ожидают выполнения: ${f.ground_orders_departure_pending}` : "Все заявки выполнены")
    : "Заявки не оформлены";
  const depOrderAction = canOrder && editable && !f.ground_service_completed
    ? button("order-departure", "Оформить заявку") : "";

  // 5. Готовность наземного обслуживания
  const groundTone = f.ground_service_completed ? "done" : canConfirmGround ? "progress" : "pending";
  const groundTitle = f.ground_service_completed ? "Готовность наземного обслуживания подтверждена" : "Готовность наземного обслуживания";
  let groundMeta = "Ожидается назначение самолёта";
  if (f.ground_service_completed) {
    groundMeta = showGroundAuthor && f.ground_service_completed_by_name
      ? `${escapeHtml(f.ground_service_completed_by_name)} · ${fmtDate(f.ground_service_completed_at)}`
      : (f.ground_service_completed_at ? fmtDate(f.ground_service_completed_at) : "Подтверждена");
  } else if (f.aircraft) {
    groundMeta = !f.preflight_check_passed
      ? "Ожидается прохождение предполётного осмотра"
      : f.ground_orders_departure === 0
        ? `Ожидается оформление заявок для ${escapeHtml(f.aircraft.tail_number)}`
        : f.ground_orders_departure_pending > 0
          ? `Ожидается выполнение заявок (${f.ground_orders_departure_pending})`
          : "Заявки выполнены — ожидается подтверждение готовности";
  }
  let groundAction = "";
  if (ground && editable && f.aircraft) {
    groundAction = f.ground_service_completed
      ? button("reopen-ground", "Снять подтверждение")
      : button("confirm-ground", "Подтвердить готовность", "success", !canConfirmGround);
  }

  // 6. Вылет и 7. Прибытие
  const depMeta = `План: ${fmtDate(f.scheduled_departure)}${f.actual_departure ? ` · <span class="text-body fw-semibold">Факт: ${fmtDate(f.actual_departure)}</span>` : departed ? " · Факт: —" : ""}`;
  const arrMeta = `План: ${fmtDate(f.scheduled_arrival)}${f.actual_arrival ? ` · <span class="text-body fw-semibold">Факт: ${fmtDate(f.actual_arrival)}</span>` : finished ? " · Факт: —" : ""}`;

  // 8. Обслуживание по прибытии
  const arrOrdersTone = f.arrival_service_status === "Завершено" || f.arrival_service_status === "Выполнено"
    ? "done" : f.arrival_service_status === "В процессе" ? "progress" : "pending";
  const arrOrdersMeta = `<span class="badge ${groundBadgeClass(f.arrival_service_status)}">${escapeHtml(f.arrival_service_status)}</span>`;
  const arrOrderAction = canOrder ? button("order-arrival", "Оформить заявку") : "";

  get("fc-title").innerHTML =
    `Рейс ${escapeHtml(f.flight_number)} <span class="badge bg-secondary ms-1">${escapeHtml(f.status)}</span>`;
  get("fc-body").dataset.flightId = flightId;
  get("fc-body").innerHTML = `
    <div class="d-flex align-items-center justify-content-between flex-wrap gap-2 mb-3">
      <div>
        <strong>${escapeHtml(f.departure_airport.city)} (${escapeHtml(f.departure_airport.iata_code)}) → ${escapeHtml(f.arrival_airport.city)} (${escapeHtml(f.arrival_airport.iata_code)})</strong>
        ${f.change_reason ? `<div class="small text-muted">${escapeHtml(f.change_reason)}</div>` : ""}
      </div>
      ${editable && dispatcher ? button("edit", "Изменить время") : ""}
    </div>
    <ul class="list-group">
      ${stepItem(acTone, acTitle, acMeta, acAction)}
      ${stepItem(crewTone, crewTitle, crewMeta, crewAction, crewExtra)}
      ${stepItem(preflightTone, preflightTitle, preflightMeta, preflightActions.join(""))}
      ${stepItem(depOrdersTone, `Наземное обслуживание · вылет ${escapeHtml(f.departure_airport.iata_code)}`, depOrdersMeta, depOrderAction, ground ? renderOrderRows(false) : "")}
      ${stepItem(groundTone, groundTitle, groundMeta, groundAction)}
      ${stepItem(departed ? "done" : "pending", departed ? "Вылет зарегистрирован" : "Вылет", depMeta)}
      ${stepItem(finished ? "done" : "pending", finished ? "Прибытие зарегистрировано" : "Прибытие", arrMeta)}
      ${stepItem(arrOrdersTone, `Обслуживание по прибытии · ${escapeHtml(f.arrival_airport.iata_code)}`, arrOrdersMeta, arrOrderAction, ground ? renderOrderRows(true) : "")}
    </ul>`;

  let actions = "";
  if (dispatcher && editable) {
    if (!f.ground_orders_open) actions += button("cancel", "Отменить рейс", "outline-danger");
    actions += button("start", "Зарегистрировать вылет", "success", !canStart);
  }
  if (dispatcher && f.status === "Выполняется") {
    actions = button("finish", "Зарегистрировать прибытие", "success");
  }
  get("fc-actions").innerHTML = actions;
  get("fc-actions").classList.toggle("d-none", !actions);
  showModal("modal-flight-card");
}

function openEditFlight(flightId) {
  hideModal("modal-flight-card");
  const f = getFlight(flightId);

  get("ff-id").value = f.id;
  get("ff-title").textContent = `Изменить расписание ${f.flight_number}`;
  get("ff-number").value = f.flight_number;
  get("ff-dep").value = f.departure_airport_id;
  get("ff-arr").value = f.arrival_airport_id;
  get("ff-type").value = f.aircraft_type_id;

  ["ff-number", "ff-dep", "ff-arr", "ff-type"].forEach((id) => (get(id).disabled = true));
  get("ff-dep-time").value = f.scheduled_departure.slice(0, 16);
  get("ff-arr-time").value = f.scheduled_arrival.slice(0, 16);
  get("ff-reason").value = f.change_reason || "";
  get("ff-reason-group").classList.remove("d-none");
  hideError("ff-error");

  showModal("modal-flight-form");
}

async function changeFlightStatus(flightId, payload, message, keepOpen = false) {
  await api(`/api/flights/${flightId}`, "PUT", payload);
  showSuccess(message);
  await refresh(loadFlights);
  if (keepOpen) await openFlightCard(flightId);
  else hideModal("modal-flight-card");
}

function startPreflightCheck(flightId) {
  const f = getFlight(flightId);
  if (!f?.aircraft) return;
  hideModal("modal-flight-card");
  openPreflightCheckModal(f, async (reopenCard) => {
    await refresh(loadFlights);
    if (reopenCard) await openFlightCard(flightId);
  });
}

async function showPreflightCheck(flightId) {
  const f = getFlight(flightId);
  if (!f?.preflight_check_id) return;
  hideModal("modal-flight-card");
  await viewPreflightCheck(f.preflight_check_id, () => openFlightCard(flightId));
}

function reportFlightMalfunction(flightId) {
  const f = getFlight(flightId);
  if (!f?.aircraft) return;
  hideModal("modal-flight-card");
  openMalfunctionForm({
    aircraft: { id: f.aircraft.id, tail_number: f.aircraft.tail_number, type_name: f.aircraft_type.name },
    onCreated: async () => {
      await refresh(loadFlights);
      await openFlightCard(flightId);
    },
  });
}

async function toggleGroundService(flightId, completed) {
  await api(`/api/flights/${flightId}/ground-service`, "POST", { completed });
  showSuccess(completed ? "Готовность наземного обслуживания подтверждена" : "Подтверждение готовности снято");
  await refresh(loadFlights);
  await openFlightCard(flightId);
}

async function openCreateGroundOrder(flightId, arrival) {
  const f = getFlight(flightId);
  if (!f) return;
  hideModal("modal-flight-card");
  await openOrderCreateModal({
    flight: f, arrival,
    onCreated: async () => {
      await refresh(loadFlights);
      await openFlightCard(flightId);
    },
  });
}

async function openAssignAircraft(flightId) {
  const list = await api(`/api/flights/${flightId}/available-aircrafts`);
  hideModal("modal-flight-card");
  get("aa-flight-id").value = flightId;
  hideError("aa-error");

  const box = get("aa-list");

  if (!list.length) {
    box.innerHTML = `<div class="alert alert-warning mb-0 small">На это время нет свободных самолётов нужного типа. Проверьте расписание рейсов.</div>`;
    get("aa-submit").disabled = true;
  } else {
    get("aa-submit").disabled = false;
    box.innerHTML = list.map((ac, i) => {
      const loc = ac.current_airport_iata
        ? `${ac.current_airport_iata} (${ac.current_airport_city})`
        : "В полёте";
      return `
        <label class="list-group-item d-flex justify-content-between align-items-center gap-2">
          <span class="d-flex align-items-center gap-2">
            <input class="form-check-input mt-0" type="radio" name="aa-radio" value="${ac.id}" ${i === 0 ? "checked" : ""}>
            <strong>${escapeHtml(ac.tail_number)}</strong>
          </span>
          <span class="small text-muted">${escapeHtml(loc)}</span>
        </label>`;
    }).join("");
  }
  showModal("modal-assign-aircraft");
}

async function openAssignCrew(flightId) {
  const avail = await api(`/api/flights/${flightId}/available-crew`);
  hideModal("modal-flight-card");
  const f = getFlight(flightId);

  get("ac-flight-id").value = flightId;
  hideError("ac-error");
  get("ac-req-info").textContent =
    `Норматив для ${f.aircraft_type.name}: пилотов — ${f.crew_stats.pilots_required}, бортпроводников — ${f.crew_stats.attendants_required}.`;

  const renderList = (items) =>
    items.map((c) => `
      <label class="list-group-item d-flex gap-2 small">
        <input class="form-check-input ac-cb" type="checkbox" value="${c.id}" ${f.crew_ids.includes(c.id) ? "checked" : ""}>
        <span>${escapeHtml(c.full_name)}</span>
      </label>`).join("") || `<div class="text-muted small p-2">Нет доступных</div>`;

  get("ac-pilots").innerHTML = renderList(avail.filter((c) => c.position === "Пилот"));
  get("ac-attendants").innerHTML = renderList(avail.filter((c) => c.position === "Бортпроводник"));
  showModal("modal-assign-crew");
}

const flightActions = {
  edit: openEditFlight,
  start: (id) => actualTimeForm("Фактический вылет (МСК)", "Сохранить", (dt) =>
    changeFlightStatus(id, { status: "Выполняется", actual_departure: dt }, `Вылет рейса ${getFlight(id).flight_number} зарегистрирован`, true)),
  finish: (id) => actualTimeForm("Фактическое прибытие (МСК)", "Сохранить", (dt) =>
    changeFlightStatus(id, { status: "Завершен", actual_arrival: dt }, `Прибытие рейса ${getFlight(id).flight_number} зарегистрировано`, true)),
  cancel: (id) => reasonForm("fc-actions", "Причина отмены рейса (необязательно)", 255,
    "Отменить рейс", (reason) => changeFlightStatus(id, { status: "Отменен", change_reason: reason }, `Рейс ${getFlight(id).flight_number} отменён`)),
  "assign-aircraft": openAssignAircraft,
  "assign-crew": openAssignCrew,
  "preflight-check": startPreflightCheck,
  "preflight-view": showPreflightCheck,
  "report-malfunction": reportFlightMalfunction,
  "order-departure": (id) => openCreateGroundOrder(id, false),
  "order-arrival": (id) => openCreateGroundOrder(id, true),
  "confirm-ground": (id) => toggleGroundService(id, true),
  "reopen-ground": (id) => toggleGroundService(id, false),
};

export function initFlights() {
  get("filter-flight-q").addEventListener("input", renderFlights);

  get("flights-tbody").addEventListener("click", (e) => {
    const row = e.target.closest("tr[data-flight-id]");
    if (row) refresh(() => openFlightCard(Number(row.dataset.flightId)));
  });

  get("modal-flight-card").addEventListener("click", async (e) => {
    const performBtn = e.target.closest("button[data-perform-order]");
    if (performBtn) {
      const flightId = Number(get("fc-body").dataset.flightId);
      performBtn.disabled = true;
      try {
        await api(`/api/orders/${performBtn.dataset.performOrder}/perform`, "POST");
        showSuccess("Выполнение заявки подтверждено");
        await refresh(loadFlights);
        await openFlightCard(flightId);
      } catch (err) {
        if (err.status !== 401) showAppError(err.message);
        performBtn.disabled = false;
      }
      return;
    }

    const order = e.target.closest("[data-fc-order-id]");
    if (order) {
      const id = Number(get("fc-body").dataset.flightId);
      hideModal("modal-flight-card");
      try {
        await openOrderCard(Number(order.dataset.fcOrderId), loadFlights);
        get("modal-order-card").addEventListener("hidden.bs.modal", () => refresh(() => openFlightCard(id)), { once: true });
      } catch (err) {
        if (err.status !== 401) showAppError(err.message);
      }
      return;
    }

    const btn = e.target.closest("button[data-action]");
    if (!btn) return;
    const flightId = Number(btn.dataset.id);
    btn.disabled = true;
    try {
      await flightActions[btn.dataset.action](flightId);
    } catch (err) {
      if (err.status !== 401) showAppError(err.message);
    } finally {
      btn.disabled = false;
    }
  });

  get("btn-open-create-flight").addEventListener("click", () => {
    get("flight-form").reset();
    get("ff-id").value = "";
    get("ff-title").textContent = "Создать рейс";
    ["ff-number", "ff-dep", "ff-arr", "ff-type"].forEach((id) => (get(id).disabled = false));
    get("ff-reason-group").classList.add("d-none");
    get("ff-arr").selectedIndex = 1;
    hideError("ff-error");
    showModal("modal-flight-form");
  });

  get("flight-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    hideError("ff-error");
    const id = get("ff-id").value;

    try {
      if (!id) {
        await api("/api/flights", "POST", {
          flight_number: get("ff-number").value,
          departure_airport_id: Number(get("ff-dep").value),
          arrival_airport_id: Number(get("ff-arr").value),
          aircraft_type_id: Number(get("ff-type").value),
          scheduled_departure: get("ff-dep-time").value,
          scheduled_arrival: get("ff-arr-time").value,
        });
      } else {
        await api(`/api/flights/${id}`, "PUT", {
          scheduled_departure: get("ff-dep-time").value,
          scheduled_arrival: get("ff-arr-time").value,
          change_reason: get("ff-reason").value.trim(),
        });
      }
      hideModal("modal-flight-form");
      showSuccess(id ? "Расписание рейса изменено" : "Рейс создан");
      await refresh(loadFlights);
    } catch (err) {
      showError("ff-error", err.message);
    }
  });

  get("assign-aircraft-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    const flightId = get("aa-flight-id").value;
    const checked = document.querySelector('input[name="aa-radio"]:checked');
    if (!checked) return;

    try {
      await api(`/api/flights/${flightId}/assign-aircraft`, "POST", { aircraft_id: Number(checked.value) });
      hideModal("modal-assign-aircraft");
      showSuccess("Самолёт назначен");
      await refresh(loadFlights);
    } catch (err) {
      showError("aa-error", err.message);
    }
  });

  get("assign-crew-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    const flightId = get("ac-flight-id").value;
    const ids = Array.from(document.querySelectorAll(".ac-cb:checked"), (cb) => Number(cb.value));

    try {
      await api(`/api/flights/${flightId}/assign-crew`, "POST", { crew_ids: ids });
      hideModal("modal-assign-crew");
      showSuccess("Экипаж назначен");
      await refresh(loadFlights);
    } catch (err) {
      showError("ac-error", err.message);
    }
  });
}
