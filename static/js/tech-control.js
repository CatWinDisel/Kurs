import { api, state } from "./api.js";
import {
  get, escapeHtml, refresh, showSuccess, fmtDate, nowMskInput,
  hideError, hideModal, showError, showModal,
} from "./utils.js";

let malfunctionCtx = null; // { aircraft?, description?, onCreated?, onCancel? }
let malfunctionSubmitted = false;
let resolveMalfId = null;
let malfunctionsList = [];
let localAircraftOptions = "";
let preflightCtx = null; // { flight, onDone, submitted }

const PREFLIGHT_ITEMS = [
  ["fuselage_ok", "Фюзеляж"],
  ["wings_ok", "Крылья и оперение"],
  ["landing_gear_ok", "Шасси"],
  ["engines_ok", "Двигатели"],
  ["hydraulics_ok", "Гидравлическая система"],
  ["lighting_ok", "Светотехническое оборудование"],
];

function isOwnAirport(airportId) {
  return !state.user?.airport_id || airportId === state.user.airport_id;
}

function preflightResultBadge(isPassed, malfunctionId) {
  if (!isPassed) return `<span class="badge bg-danger">Не пройден</span>`;
  if (malfunctionId) return `<span class="badge bg-warning text-dark">Пройден с замечаниями</span>`;
  return `<span class="badge bg-success">Пройден</span>`;
}

function severityBadge(severity) {
  return `<span class="badge ${severity === "Критическая" ? "bg-danger" : "bg-warning text-dark"}">${escapeHtml(severity)}</span>`;
}

export async function loadTechnicalControl() {
  const [data, aircrafts] = await Promise.all([api("/api/technical-control"), api("/api/aircrafts")]);
  malfunctionsList = data.malfunctions || [];

  const fmtAc = (a) => {
    const loc = a.current_airport ? a.current_airport.iata_code : "В полёте";
    return `<option value="${a.id}">${escapeHtml(a.tail_number)} (${escapeHtml(a.aircraft_type.name)} — ${escapeHtml(a.status)}, ${escapeHtml(loc)})</option>`;
  };
  const localAircrafts = state.user?.airport_id
    ? aircrafts.filter((a) => a.current_airport_id === state.user.airport_id)
    : aircrafts;
  localAircraftOptions = localAircrafts.length
    ? localAircrafts.map(fmtAc).join("")
    : `<option value="">Нет самолётов в вашем аэропорту</option>`;
  get("mlf-aircraft").innerHTML = localAircraftOptions;

  get("malf-tbody").innerHTML = malfunctionsList.map((m) => {
    let actionHtml;
    if (m.status === "Открыта") {
      if (m.aircraft_airport_id !== null && isOwnAirport(m.aircraft_airport_id)) {
        actionHtml = `<button type="button" class="btn btn-outline-success btn-sm" data-resolve-malf="${m.id}">Подтвердить устранение</button>`;
      } else {
        const loc = m.aircraft_airport_iata ? `Борт в ${escapeHtml(m.aircraft_airport_iata)}` : "В полёте";
        actionHtml = `<span class="text-muted small">${loc}</span>`;
      }
    } else {
      actionHtml = `<button type="button" class="btn btn-outline-secondary btn-sm" data-view-malf="${m.id}">Сведения</button>`;
    }
    return `
      <tr class="${m.status === "Открыта" ? "table-danger" : ""}">
        <td class="fw-bold">${escapeHtml(m.aircraft.tail_number)}</td>
        <td>${fmtDate(m.reported_at)}</td>
        <td>${severityBadge(m.severity)}</td>
        <td class="small">${escapeHtml(m.description)}</td>
        <td><span class="badge ${m.status === "Устранена" ? "bg-success" : "bg-danger"}">${escapeHtml(m.status)}</span></td>
        <td class="text-end text-nowrap">${actionHtml}</td>
      </tr>`;
  }).join("") || `<tr><td colspan="6" class="text-center text-muted py-3">Неисправностей нет</td></tr>`;

  get("preflight-tbody").innerHTML = (data.preflight_checks || []).map((pc) => `
    <tr style="cursor: pointer;" data-preflight-id="${pc.id}">
      <td>${fmtDate(pc.checked_at)}</td>
      <td class="fw-bold">${escapeHtml(pc.flight_number)}</td>
      <td>${escapeHtml(pc.tail_number)}</td>
      <td class="small">${escapeHtml(pc.checked_by_name)}</td>
      <td>${preflightResultBadge(pc.is_passed, pc.malfunction_id)}</td>
    </tr>`).join("") || `<tr><td colspan="5" class="text-center text-muted py-3">Осмотров нет</td></tr>`;
}

export function openMalfunctionForm(ctx = null) {
  malfunctionCtx = ctx;
  malfunctionSubmitted = false;
  get("malf-form").reset();
  const aircraft = get("mlf-aircraft");
  const fixedAircraft = ctx?.aircraft || null;
  if (fixedAircraft) {
    aircraft.innerHTML = `<option value="${fixedAircraft.id}">${escapeHtml(fixedAircraft.tail_number)}${fixedAircraft.type_name ? ` (${escapeHtml(fixedAircraft.type_name)})` : ""}</option>`;
    aircraft.value = fixedAircraft.id;
    aircraft.disabled = true;
    get("malf-form-title").textContent = `Неисправность · ${fixedAircraft.tail_number}`;
  } else {
    aircraft.innerHTML = localAircraftOptions;
    aircraft.disabled = false;
    get("malf-form-title").textContent = "Зарегистрировать неисправность";
  }
  get("mlf-desc").value = ctx?.description || "";
  hideError("mlf-error");
  showModal("modal-malf-form");
}

function openResolveModal(m, readonly) {
  resolveMalfId = readonly ? null : m.id;
  get("malf-resolve-form").reset();
  get("mr-title").textContent = readonly
    ? `Сведения об устранении · ${m.tail_number}`
    : `Подтвердить устранение · ${m.tail_number}`;

  get("mr-info").innerHTML = `
    <div>Бортовой номер: <strong>${escapeHtml(m.tail_number)}</strong> · ${severityBadge(m.severity)}</div>
    <div class="mt-1">Обнаружена: <strong>${fmtDate(m.reported_at)}</strong></div>
    <div class="mt-1">Неисправность: ${escapeHtml(m.description)}</div>
    ${readonly && m.resolved_by_name ? `<div class="mt-1">Подтвердил: <strong>${escapeHtml(m.resolved_by_name)}</strong></div>` : ""}`;

  const isLegacy = readonly && !m.resolution_description && !m.resolution_doc_number;
  get("mr-legacy-note").classList.toggle("d-none", !isLegacy);

  const dtInput = get("mr-resolved-at");
  const descInput = get("mr-desc");
  const docInput = get("mr-doc");

  dtInput.value = readonly ? (m.resolved_at ? m.resolved_at.slice(0, 16) : "") : nowMskInput();
  descInput.value = readonly ? (m.resolution_description || "") : "";
  docInput.value = readonly ? (m.resolution_doc_number || "") : "";

  dtInput.disabled = readonly;
  descInput.readOnly = readonly;
  docInput.readOnly = readonly;
  get("mr-submit").classList.toggle("d-none", readonly);
  get("mr-cancel").textContent = readonly ? "Закрыть" : "Отмена";

  hideError("mr-error");
  showModal("modal-malf-resolve");
}

function updatePreflightMalfunctionFields() {
  const hasFail = Boolean(document.querySelector('#preflight-check-form input[type="radio"][value="0"]:checked'));
  get("pf-severity-group").classList.toggle("d-none", !hasFail);
  if (!hasFail) get("pf-severity").value = "";
  get("pf-comment-label").textContent = hasFail ? "Описание неисправности" : "Комментарий";
}

function setPreflightMode(readonly) {
  get("preflight-check-form").querySelectorAll('input[type="radio"]').forEach((r) => {
    r.disabled = readonly;
  });
  get("pf-severity").disabled = readonly;
  if (readonly) {
    get("pf-severity-group").classList.add("d-none");
    get("pf-comment-label").textContent = "Комментарий";
  }
  get("pf-comment").readOnly = readonly;
  get("pf-submit").classList.toggle("d-none", readonly);
  get("pf-cancel").textContent = readonly ? "Закрыть" : "Отмена";
}

export function openPreflightCheckModal(flight, onDone) {
  preflightCtx = { flight, onDone, submitted: false };
  get("preflight-check-form").reset();
  get("pf-severity").value = "";
  get("pf-title").textContent = `Предполётный осмотр · ${flight.flight_number}`;
  get("pf-info").innerHTML = `
    <div class="row g-2">
      <div class="col-sm-6">Рейс: <strong>${escapeHtml(flight.flight_number)}</strong></div>
      <div class="col-sm-6">Аэропорт осмотра: <strong>${escapeHtml(flight.departure_airport.iata_code)} (${escapeHtml(flight.departure_airport.city)})</strong></div>
      <div class="col-sm-6">Бортовой номер: <strong>${escapeHtml(flight.aircraft.tail_number)}</strong></div>
      <div class="col-sm-6">Тип самолёта: <strong>${escapeHtml(flight.aircraft_type.name)}</strong></div>
    </div>`;
  get("pf-legacy-note").classList.add("d-none");
  get("pf-comment").value = "";
  hideError("pf-error");
  setPreflightMode(false);
  updatePreflightMalfunctionFields();
  showModal("modal-preflight-check");
}

export async function viewPreflightCheck(checkId, onClosed = null) {
  const pc = await api(`/api/preflight-checks/${checkId}`);
  preflightCtx = null;
  get("preflight-check-form").reset();
  get("pf-title").textContent = `Результаты предполётного осмотра · ${pc.flight_number}`;
  const badge = preflightResultBadge(pc.is_passed, pc.malfunction_id);
  const malfHtml = pc.malfunction_id
    ? `<div class="col-12">Связанная неисправность: <strong>${escapeHtml(pc.malfunction_severity)}</strong> · <span class="badge ${pc.malfunction_status === "Устранена" ? "bg-success" : "bg-danger"}">${escapeHtml(pc.malfunction_status)}</span>${pc.malfunction_description ? `<div class="text-muted mt-1">${escapeHtml(pc.malfunction_description)}</div>` : ""}</div>`
    : "";
  get("pf-info").innerHTML = `
    <div class="row g-2">
      <div class="col-sm-6">Рейс: <strong>${escapeHtml(pc.flight_number)}</strong></div>
      <div class="col-sm-6">Аэропорт осмотра: <strong>${escapeHtml(pc.airport_iata)} (${escapeHtml(pc.airport_city)})</strong></div>
      <div class="col-sm-6">Бортовой номер: <strong>${escapeHtml(pc.tail_number)}</strong></div>
      <div class="col-sm-6">Тип самолёта: <strong>${escapeHtml(pc.aircraft_type_name)}</strong></div>
      <div class="col-sm-6">Дата и время: <strong>${fmtDate(pc.checked_at)}</strong></div>
      <div class="col-sm-6">Сотрудник: <strong>${escapeHtml(pc.checked_by_name)}</strong></div>
      <div class="col-12">Итоговый результат: ${badge}</div>
      ${malfHtml}
    </div>`;
  get("pf-legacy-note").classList.toggle("d-none", !pc.is_legacy);
  for (const [key] of PREFLIGHT_ITEMS) {
    if (pc[key] !== null) {
      const radio = document.querySelector(`#preflight-check-form input[name="${key}"][value="${pc[key] ? "1" : "0"}"]`);
      if (radio) radio.checked = true;
    }
  }
  get("pf-comment").value = pc.comment || "";
  hideError("pf-error");
  setPreflightMode(true);
  if (onClosed) {
    get("modal-preflight-check").addEventListener("hidden.bs.modal", onClosed, { once: true });
  }
  showModal("modal-preflight-check");
}

export function initTechnicalControl() {
  get("malf-tbody").addEventListener("click", (e) => {
    const resolveBtn = e.target.closest("button[data-resolve-malf]");
    if (resolveBtn) {
      const m = malfunctionsList.find((item) => item.id === Number(resolveBtn.dataset.resolveMalf));
      if (m) openResolveModal(m, false);
      return;
    }
    const viewBtn = e.target.closest("button[data-view-malf]");
    if (viewBtn) {
      const m = malfunctionsList.find((item) => item.id === Number(viewBtn.dataset.viewMalf));
      if (m) openResolveModal(m, true);
    }
  });

  get("preflight-tbody").addEventListener("click", (e) => {
    const row = e.target.closest("tr[data-preflight-id]");
    if (row) refresh(() => viewPreflightCheck(Number(row.dataset.preflightId)));
  });

  get("modal-preflight-check").addEventListener("hidden.bs.modal", () => {
    const ctx = preflightCtx;
    preflightCtx = null;
    if (ctx && !ctx.submitted && ctx.onDone) ctx.onDone(true);
  });

  get("pf-items-tbody").addEventListener("change", updatePreflightMalfunctionFields);

  get("preflight-check-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    const ctx = preflightCtx;
    if (!ctx) return;
    hideError("pf-error");

    const payload = {};
    const failedLabels = [];
    for (const [key, label] of PREFLIGHT_ITEMS) {
      const checked = document.querySelector(`#preflight-check-form input[name="${key}"]:checked`);
      if (!checked) {
        return showError("pf-error", "Выберите результат проверки для каждого пункта анкеты.");
      }
      const ok = checked.value === "1";
      payload[key] = ok;
      if (!ok) failedLabels.push(label.toLowerCase());
    }

    const comment = get("pf-comment").value.trim();
    if (failedLabels.length) {
      const severity = get("pf-severity").value;
      if (!severity) {
        return showError("pf-error", "При наличии неисправных пунктов выберите критичность неисправности.");
      }
      if (!comment) {
        return showError("pf-error", "При наличии неисправных пунктов необходимо заполнить описание неисправности.");
      }
      const prefix = `Предполётный осмотр ${ctx.flight.flight_number}. Неисправные элементы — ${failedLabels.join(", ")}. `;
      if (prefix.length + comment.length > 500) {
        return showError("pf-error", `Слишком длинное описание: максимум ${500 - prefix.length} символов.`);
      }
      payload.malfunction_severity = severity;
    } else {
      payload.malfunction_severity = null;
    }
    payload.comment = comment || null;

    const btn = get("pf-submit");
    if (btn.disabled) return;
    btn.disabled = true;
    try {
      const res = await api(`/api/flights/${ctx.flight.id}/preflight-check`, "POST", payload);
      ctx.submitted = true;
      hideModal("modal-preflight-check");
      const msg = !res.is_passed
        ? "Осмотр не пройден, критическая неисправность добавлена в журнал"
        : res.malfunction_id
          ? "Осмотр пройден с замечаниями, неисправность добавлена в журнал"
          : "Предполётный осмотр пройден";
      showSuccess(msg);
      await ctx.onDone(true);
    } catch (err) {
      showError("pf-error", err.message);
    } finally {
      btn.disabled = false;
    }
  });

  get("modal-malf-form").addEventListener("hidden.bs.modal", () => {
    const ctx = malfunctionCtx;
    malfunctionCtx = null;
    if (!malfunctionSubmitted && ctx?.onCancel) ctx.onCancel();
  });

  get("btn-open-malf").addEventListener("click", () => openMalfunctionForm());

  get("malf-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    hideError("mlf-error");
    const ctx = malfunctionCtx;
    const aircraftId = ctx?.aircraft?.id ?? Number(get("mlf-aircraft").value);
    try {
      await api("/api/malfunctions", "POST", {
        aircraft_id: aircraftId,
        severity: get("mlf-severity").value,
        description: get("mlf-desc").value,
      });
      malfunctionSubmitted = true;
      hideModal("modal-malf-form");
      showSuccess("Неисправность зарегистрирована");
      if (ctx?.onCreated) await ctx.onCreated();
      else await refresh(loadTechnicalControl);
    } catch (err) {
      showError("mlf-error", err.message);
    }
  });

  get("malf-resolve-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    if (!resolveMalfId) return;
    hideError("mr-error");
    const btn = get("mr-submit");
    if (btn.disabled) return;
    btn.disabled = true;
    try {
      await api(`/api/malfunctions/${resolveMalfId}/resolve`, "POST", {
        resolved_at: get("mr-resolved-at").value,
        resolution_description: get("mr-desc").value.trim(),
        resolution_doc_number: get("mr-doc").value.trim(),
      });
      hideModal("modal-malf-resolve");
      showSuccess("Устранение неисправности подтверждено");
      await refresh(loadTechnicalControl);
    } catch (err) {
      showError("mr-error", err.message);
    } finally {
      btn.disabled = false;
    }
  });
}
