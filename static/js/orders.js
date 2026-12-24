import { api, state } from "./api.js";
import {
  get, reasonForm, escapeHtml, amountCells, refresh, showSuccess, fmtDate, fmtDateOnly, fmtMoney, fmtQty,
  hideError, hideModal, showError, showModal, orderStatusBadge,
} from "./utils.js";

let allOrders = [];
let createCtx = null; // { flight, arrival, airportId, onCreated }
let currentOrderCard = null;
let orderCardOnUpdated = null;

function canWriteOrder() {
  return state.user?.role_code === "ground";
}

export async function loadOrders() {
  allOrders = await api("/api/orders");
  renderOrders();
}

export function renderOrders() {
  const q = get("filter-order-q").value.trim().toLowerCase();

  const filtered = allOrders.filter((o) => {
    const hay = `${o.order_number} ${o.flight_number} ${o.flight_dep_iata} ${o.flight_arr_iata} ${o.tail_number} ${o.contractor_name} ${o.contract_number} ${o.acceptance_doc_number || ""}`.toLowerCase();
    return hay.includes(q);
  });

  get("orders-tbody").innerHTML = filtered.map((o) => `
    <tr style="cursor: pointer;" data-order-id="${o.id}">
      <td class="fw-bold">${escapeHtml(o.order_number)}</td>
      <td>
        Рейс <strong>${escapeHtml(o.flight_number)}</strong> (${escapeHtml(o.flight_dep_iata)}→${escapeHtml(o.flight_arr_iata)})
        <br><small class="text-muted">${escapeHtml(o.tail_number)} · ${o.is_arrival ? "Прибытие" : "Вылет"} (${escapeHtml(o.airport_iata)})</small>
      </td>
      <td>${escapeHtml(o.contractor_name)}</td>
      <td><span class="text-muted">${fmtDateOnly(o.planned_date)}</span><br>${fmtDateOnly(o.performed_at)}</td>
      <td class="text-end text-nowrap"><span class="text-muted">${fmtMoney(o.planned_total)}</span><br>${o.status === "Завершена" ? fmtMoney(o.actual_total) : "—"}</td>
      <td><span class="badge ${orderStatusBadge(o.status)}">${escapeHtml(o.status)}</span></td>
    </tr>`).join("") || `<tr><td colspan="6" class="text-center text-muted py-3">Заявки не найдены</td></tr>`;
}

// --- Выбор услуг по действующим договорам ---
export async function openOrderCreateModal(ctx) {
  createCtx = ctx;
  const f = ctx.flight;
  const airport = ctx.arrival ? f.arrival_airport : f.departure_airport;
  ctx.airportId = ctx.arrival ? f.arrival_airport_id : f.departure_airport_id;

  get("oc-notes").value = "";
  hideError("oc-error");
  get("oc-planned-date").value = (ctx.arrival ? f.scheduled_arrival : f.scheduled_departure).slice(0, 10);
  get("oc-basis-info").innerHTML =
    `<strong>Рейс ${escapeHtml(f.flight_number)}</strong> · Борт: <strong>${escapeHtml(f.aircraft.tail_number)}</strong> · `
    + `${ctx.arrival ? "Прибытие" : "Вылет"}: <strong>${escapeHtml(airport.iata_code)} (${escapeHtml(airport.city)})</strong>`;

  showModal("modal-order-create");
  await reloadAvailableContracts();
}

async function reloadAvailableContracts() {
  const ctx = createCtx;
  const serviceDate = get("oc-planned-date").value;
  const body = get("oc-items-tbody");
  body.innerHTML = "";
  hideError("oc-error");
  get("oc-no-tariffs").classList.add("d-none");
  updateCreateTotal();
  if (!serviceDate) return;
  const params = new URLSearchParams({ airport_id: ctx.airportId, service_date: serviceDate });
  try {
    const tariffs = await api(`/api/contracts/available-services?${params}`);
    if (ctx !== createCtx || serviceDate !== get("oc-planned-date").value) return;
    get("oc-no-tariffs").classList.toggle("d-none", tariffs.length > 0);
    const services = new Map();
    for (const t of tariffs) {
      if (!services.has(t.service_id)) services.set(t.service_id, []);
      services.get(t.service_id).push(t);
    }
    body.innerHTML = Array.from(services.values(), serviceRow).join("");
    updateCreateTotal();
  } catch (err) {
    showError("oc-error", err.message);
  }
}

function serviceRow(tariffs) {
  const t = tariffs[0];
  const name = escapeHtml(t.service_name);
  const provider = tariffs.length === 1
    ? `<span title="Договор № ${escapeHtml(t.contract_number)}">${escapeHtml(t.contractor_name)}</span>`
    : `<select class="form-select form-select-sm" aria-label="Исполнитель — ${name}">
        ${tariffs.map((v) => `<option value="${v.contract_id}" data-price="${v.price}">${escapeHtml(v.contractor_name)}</option>`).join("")}
      </select>`;
  return `<tr data-service-id="${t.service_id}" data-contract-id="${t.contract_id}" data-price="${t.price}">
    <td><label class="d-flex gap-2"><input type="checkbox" class="form-check-input flex-shrink-0 oc-check">
      <span>${name} <span class="text-muted">(${escapeHtml(t.service_unit)})</span></span></label></td>
    <td>${provider}</td>
    <td class="text-end text-nowrap oc-price"></td>
    <td><input type="number" class="form-control form-control-sm oc-qty" aria-label="Количество — ${name}" min="0.001" step="0.001" value="1" required disabled></td>
    <td class="text-end text-nowrap fw-semibold oc-sum">—</td>
  </tr>`;
}

function updateCreateTotal() {
  let total = 0;
  let count = 0;
  const contracts = new Set();
  for (const tr of get("oc-items-tbody").querySelectorAll("tr")) {
    const option = tr.querySelector("option:checked");
    if (option) {
      tr.dataset.contractId = option.value;
      tr.dataset.price = option.dataset.price;
    }
    tr.querySelector(".oc-price").textContent = fmtMoney(tr.dataset.price);
    const checked = tr.querySelector(".oc-check").checked;
    const qtyInput = tr.querySelector(".oc-qty");
    qtyInput.disabled = !checked;
    if (!checked) {
      tr.querySelector(".oc-sum").textContent = "—";
      continue;
    }
    const qty = Number(qtyInput.value || 0);
    const sum = qty > 0 ? Math.round(qty * Number(tr.dataset.price) * 100) / 100 : 0;
    contracts.add(tr.dataset.contractId);
    total += sum;
    count += 1;
    tr.querySelector(".oc-sum").textContent = qty > 0 ? fmtMoney(sum) : "—";
  }
  get("oc-submit").disabled = !count;
  get("oc-total-preview").textContent = `Услуг: ${count} · Заявок: ${contracts.size} · Итого: ${fmtMoney(total)}`;
}

// --- Карточка заявки, приёмка и корректировка ---
export async function openOrderCard(orderId, onUpdated = null) {
  orderCardOnUpdated = onUpdated;
  currentOrderCard = await api(`/api/orders/${orderId}`);
  renderOrderCard();
  showModal("modal-order-card");
}

function renderOrderCard() {
  const card = currentOrderCard;
  const o = card.order;
  const editable = canWriteOrder();
  get("ordc-title").textContent = `Заявка ${o.order_number} · ${o.is_arrival ? "Прибытие" : "Вылет"} (${o.status})`;

  const arrivalWaiting = o.is_arrival && o.flight_status !== "Завершен" && o.status === "Оформлена";
  const depClosed = !o.is_arrival && o.flight_status !== "Запланирован" && o.status === "Оформлена";
  const wrongAircraft = !o.is_arrival && o.flight_aircraft_id != null && o.aircraft_id !== o.flight_aircraft_id;
  const preflightWaiting = !o.is_arrival && o.status === "Оформлена" && !depClosed && !wrongAircraft && !o.flight_preflight_passed;
  const showPerformBtn = o.status === "Оформлена" && editable && !arrivalWaiting && !depClosed && !wrongAircraft;
  const canAccept = editable && o.status === "Выполнена" && (!o.is_arrival || o.flight_status === "Завершен");
  const workHtml = canAccept
    ? buildAcceptanceFormHtml(card)
    : buildReadonlyItemsHtml(card, editable);

  const performedBar = o.performed_by_name
    ? `<div class="p-2 bg-light border rounded small mb-3"><strong>Выполнение подтверждено:</strong> ${escapeHtml(o.performed_by_name)} (${fmtDate(o.performed_at)})</div>`
    : "";

  get("ordc-body").innerHTML = `
    <div class="row g-2 mb-3 small">
      <div class="col-md-6"><div class="p-2 bg-light rounded h-100">
        <div>Рейс <strong>${escapeHtml(o.flight_number)}</strong> (${escapeHtml(o.flight_dep_iata)}→${escapeHtml(o.flight_arr_iata)})</div>
        <div class="mt-1">Борт: <strong>${escapeHtml(o.tail_number)}</strong></div>
        <div>Аэропорт: <strong>${escapeHtml(o.airport_iata)}</strong> (${escapeHtml(o.airport_city)}) · План. дата: <strong>${fmtDateOnly(o.planned_date)}</strong></div>
        <div class="mt-1">Оформил: ${escapeHtml(o.created_by_name)}</div>
      </div></div>
      <div class="col-md-6"><div class="p-2 bg-light rounded h-100">
        <div>Исполнитель: <strong>${escapeHtml(o.contractor_name)}</strong></div>
        <div>Договор: <strong>№ ${escapeHtml(o.contract_number)}</strong></div>
        <div class="mt-1">План: <strong>${fmtMoney(o.planned_total)}</strong> · Факт: <strong id="ordc-total">${o.status === "Завершена" ? fmtMoney(o.actual_total) : "—"}</strong></div>
        ${o.notes ? `<div class="text-muted mt-1">Примечание: ${escapeHtml(o.notes)}</div>` : ""}
      </div></div>
    </div>
    ${arrivalWaiting ? '<p class="small text-muted">Подтверждение выполнения и документальная приёмка доступны после завершения рейса.</p>' : ""}
    ${depClosed ? '<p class="small text-muted">Подтверждение выполнения услуг аэропорта отправления доступно до вылета рейса.</p>' : ""}
    ${preflightWaiting ? '<p class="small text-muted">Подтверждение выполнения доступно после прохождения предполётного осмотра.</p>' : ""}
    ${performedBar}
    ${workHtml}
    <div id="ordc-action-error" class="alert alert-danger py-2 small mt-2 d-none"></div>`;

  if (canAccept) {
    updateAcceptPrices();
    bindAcceptanceForm();
  } else {
    bindCorrectionActions();
  }

  const actions = [];
  if (showPerformBtn) {
    actions.push(`<button type="button" class="btn btn-success btn-sm" id="btn-ord-perform" ${preflightWaiting ? "disabled" : ""}>Подтвердить выполнение</button>`);
  }
  if (o.status === "Оформлена" && editable) {
    actions.push(`<button type="button" class="btn btn-outline-danger btn-sm" id="btn-ord-cancel">Отменить заявку</button>`);
  }
  get("ordc-actions").innerHTML = actions.join("");

  const performBtn = get("btn-ord-perform");
  if (performBtn) {
    performBtn.onclick = async () => {
      hideError("ordc-action-error");
      performBtn.disabled = true;
      try {
        await api(`/api/orders/${o.id}/perform`, "POST");
        showSuccess(`Выполнение заявки ${o.order_number} подтверждено`);
        await refreshAfterOrderChange(o.id);
      } catch (err) {
        showError("ordc-action-error", err.message);
        performBtn.disabled = false;
      }
    };
  }

  const cancelBtn = get("btn-ord-cancel");
  if (cancelBtn) {
    cancelBtn.onclick = () => reasonForm("ordc-actions", "Причина отмены заявки (необязательно). Отменить можно до выполнения работ.", 300,
      "Отменить заявку", async (reason) => {
        await api(`/api/orders/${o.id}/cancel`, "POST", { cancel_reason: reason || null });
        showSuccess(`Заявка ${o.order_number} отменена`);
        await refreshAfterOrderChange(o.id);
      });
  }
}

function buildAcceptanceFormHtml(card) {
  return `
    <form id="ord-accept-form">
      <div class="col-md-6 mb-3">
        <label for="oa-doc-num" class="form-label small mb-1">Номер листа учёта услуг (ЛУУ)</label>
        <input type="text" id="oa-doc-num" maxlength="50" class="form-control form-control-sm" required placeholder="Например, ЛУУ-2026-105">
      </div>
      <div class="table-responsive mb-2">
        <table class="table align-middle mb-0" style="table-layout: fixed; min-width: 900px; font-variant-numeric: tabular-nums;">
          <thead class="table-light">
            <tr>
              <th>Услуга</th>
              <th class="text-center" style="width: 11%;">Заказано</th>
              <th class="text-center" style="width: 12%;">Принято</th>
              <th class="text-end" style="width: 13%;">Тариф</th>
              <th class="text-end" style="width: 15%;">Сумма</th>
              <th class="ps-3" style="width: 24%;">Причина расхождения</th>
            </tr>
          </thead>
          <tbody id="oa-items-tbody">
            ${card.items.map((i) => `
              <tr data-item-id="${i.id}" data-price="${i.price}">
                <td>${escapeHtml(i.service_name)} <small class="text-muted">(${escapeHtml(i.service_unit)})</small></td>
                <td class="text-center">${fmtQty(i.ordered_qty)}</td>
                <td><input type="number" class="form-control form-control-sm text-center oa-qty" min="0" step="0.001" value="${i.ordered_qty}" required></td>
                <td class="text-end text-nowrap small oa-price-cell">${fmtMoney(i.price)}</td>
                <td class="text-end text-nowrap small fw-bold oa-sum">—</td>
                <td class="ps-3"><input type="text" class="form-control form-control-sm oa-reason" maxlength="300" placeholder="Если объём отличается"></td>
              </tr>`).join("")}
          </tbody>
        </table>
      </div>
      <div id="oa-total-preview" class="small fw-bold text-end mb-2"></div>
      <div id="oa-error" class="alert alert-danger py-2 small d-none"></div>
      <button type="submit" id="oa-submit-btn" class="btn btn-success btn-sm">Зафиксировать приёмку и завершить заявку</button>
    </form>`;
}

function buildReadonlyItemsHtml(card, editable) {
  const o = card.order;
  const canCorrect = o.status === "Завершена" && editable && !o.locked_by_invoice;
  return `
    ${o.status === "Завершена" ? `
      <div class="p-2 bg-light border rounded small mb-3 d-flex flex-wrap justify-content-between gap-2">
        <div>
          <strong>Приёмка:</strong> документ № <strong>${escapeHtml(o.acceptance_doc_number)}</strong> ·
          ${!o.performed_by_name ? `дата услуг: ${fmtDateOnly(o.performed_at)} ·` : ""}
          принял: ${escapeHtml(o.accepted_by_name)} (${fmtDate(o.accepted_at)})
        </div>
        ${o.locked_by_invoice ? `<span class="badge bg-secondary align-self-center">Согласован счёт — правки заблокированы</span>` : ""}
      </div>` : ""}
    ${o.cancel_reason ? `<div class="alert alert-secondary py-2 small"><strong>Причина отмены:</strong> ${escapeHtml(o.cancel_reason)}</div>` : ""}
    <div class="table-responsive">
      <table class="table small align-middle mb-0">
        <thead class="table-light">
          <tr>
            <th>Услуга</th><th>Этап</th><th class="text-end">Количество</th>
            <th class="text-end">Тариф</th><th class="text-end">Сумма</th>
            ${canCorrect ? '<th class="text-end">Действие</th>' : ""}
          </tr>
        </thead>
        ${card.items.map((i) => {
          const accepted = i.actual_qty !== null;
          const notes = [];
          if (i.discrepancy_reason) notes.push(`Причина расхождения: ${escapeHtml(i.discrepancy_reason)}`);
          if (i.correction_reason) notes.push(`Корректировка (${escapeHtml(i.corrected_by_name)}): ${escapeHtml(i.correction_reason)}`);
          return `
            <tbody class="border-top">
              <tr>
                <th scope="rowgroup" rowspan="${accepted ? 2 : 1}" class="text-break">
                  ${escapeHtml(i.service_name)} <span class="fw-normal text-muted">(${escapeHtml(i.service_unit)})</span>
                </th>
                ${amountCells("Заказано", i.ordered_qty, i.price, i.planned_amount)}
                ${canCorrect ? `<td rowspan="2" class="text-end"><button class="btn btn-outline-primary btn-sm" data-correct-item="${i.id}">Скорректировать</button></td>` : ""}
              </tr>
              ${accepted ? `<tr class="${Number(i.ordered_qty) !== Number(i.actual_qty) ? "table-warning" : ""}">
                ${amountCells("Принято", i.actual_qty, i.price, i.actual_amount)}
              </tr>` : ""}
              ${notes.length ? `<tr><td colspan="${canCorrect ? 6 : 5}" class="text-muted text-break">${notes.join("<br>")}</td></tr>` : ""}
            </tbody>`;
        }).join("")}
      </table>
    </div>`;
}

function updateAcceptPrices() {
  let total = 0;
  for (const tr of get("oa-items-tbody").querySelectorAll("tr")) {
    const qty = Number(tr.querySelector(".oa-qty")?.value || 0);
    const sum = Math.round(qty * Number(tr.dataset.price) * 100) / 100;
    total += sum;
    tr.querySelector(".oa-sum").textContent = fmtMoney(sum);
  }
  get("oa-total-preview").textContent = `Итого по приёмке: ${fmtMoney(total)}`;
}

function bindAcceptanceForm() {
  const o = currentOrderCard.order;
  const tbody = get("oa-items-tbody");
  tbody.addEventListener("input", updateAcceptPrices);

  get("ord-accept-form").onsubmit = async (e) => {
    e.preventDefault();
    hideError("oa-error");
    const items = Array.from(tbody.querySelectorAll("tr")).map((tr) => ({
      item_id: Number(tr.dataset.itemId),
      actual_qty: Number(tr.querySelector(".oa-qty").value),
      discrepancy_reason: tr.querySelector(".oa-reason").value.trim() || null,
    }));
    try {
      await api(`/api/orders/${o.id}/accept`, "POST", {
        acceptance_doc_number: get("oa-doc-num").value.trim(),
        items,
      });
      showSuccess(`Приёмка по заявке ${o.order_number} оформлена`);
      await refreshAfterOrderChange(o.id);
    } catch (err) {
      showError("oa-error", err.message);
    }
  };
}

function bindCorrectionActions() {
  const { order, items } = currentOrderCard;
  const body = get("ordc-body");
  body.onclick = (e) => {
    const btn = e.target.closest("button[data-correct-item]");
    if (!btn) return;
    const item = items.find((i) => i.id === Number(btn.dataset.correctItem));
    const group = btn.closest("tbody");
    const row = group.rows[1]; // Строка «Принято»
    body.querySelectorAll("[data-correct-item]").forEach((b) => b.disabled = true);
    btn.parentElement.innerHTML = `
      <button form="correction" class="btn btn-primary btn-sm">Сохранить</button>
      <button type="button" id="cancel-correction" class="btn btn-outline-secondary btn-sm">Отмена</button>`;
    row.cells[1].innerHTML = `<input id="correct-qty" form="correction" aria-label="Принято"
      class="form-control form-control-sm text-end ms-auto" style="width: 7rem"
      inputmode="decimal" required value="${String(item.actual_qty).replace(".", ",")}">`;
    row.insertAdjacentHTML("afterend", `<tr><td colspan="6">
      <form id="correction" class="d-flex align-items-center gap-2">
        <label for="correct-reason" class="text-nowrap">Причина исправления</label>
        <input id="correct-reason" class="form-control form-control-sm" required maxlength="300">
      </form>
    </td></tr>`);

    const form = get("correction");
    const qty = get("correct-qty");
    const reason = get("correct-reason");
    qty.pattern = "[0-9]{1,7}([,.][0-9]{1,3})?";
    qty.title = "До трёх знаков после запятой";
    qty.select();
    get("cancel-correction").onclick = renderOrderCard;
    qty.oninput = () => {
      const value = Number(qty.value.replace(",", "."));
      const sum = Math.round(value * Number(item.price) * 100) / 100;
      const total = Number(order.actual_total) - Number(item.actual_amount) + sum;
      row.cells[3].textContent = qty.validity.valid ? fmtMoney(sum) : "—";
      get("ordc-total").textContent = qty.validity.valid ? fmtMoney(total) : "—";
      row.classList.toggle("table-warning", value !== Number(item.ordered_qty));
    };
    form.onsubmit = async (event) => {
      event.preventDefault();
      if (!reason.value.trim()) return showError("ordc-action-error", "Укажите причину исправления.");
      hideError("ordc-action-error");
      group.inert = true;
      try {
        await api(`/api/orders/${order.id}/correct`, "POST", {
          item_id: item.id,
          actual_qty: Number(qty.value.replace(",", ".")),
          correction_reason: reason.value.trim(),
        });
        showSuccess("Фактический объём скорректирован");
        await refreshAfterOrderChange(order.id);
      } catch (err) {
        group.inert = false;
        showError("ordc-action-error", err.message);
      }
    };
  };
}

async function refreshAfterOrderChange(orderId) {
  currentOrderCard = await api(`/api/orders/${orderId}`);
  renderOrderCard();
  if (!get("page-orders").classList.contains("d-none")) await refresh(loadOrders);
  if (orderCardOnUpdated) await orderCardOnUpdated();
}

export function initOrders() {
  get("filter-order-q").addEventListener("input", renderOrders);

  get("orders-tbody").addEventListener("click", (e) => {
    const row = e.target.closest("tr[data-order-id]");
    if (row) openOrderCard(Number(row.dataset.orderId));
  });

  get("oc-planned-date").addEventListener("change", reloadAvailableContracts);
  get("oc-items-tbody").addEventListener("input", updateCreateTotal);

  get("order-create-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    hideError("oc-error");
    const items = [];
    for (const tr of get("oc-items-tbody").querySelectorAll("tr")) {
      if (tr.querySelector(".oc-check").checked) {
        items.push({
          contract_id: Number(tr.dataset.contractId),
          service_id: Number(tr.dataset.serviceId),
          ordered_qty: Number(tr.querySelector(".oc-qty").value),
        });
      }
    }
    if (!items.length || get("oc-submit").disabled) return;
    get("oc-submit").disabled = true;
    try {
      const res = await api("/api/orders", "POST", {
        flight_id: createCtx.flight.id,
        planned_date: get("oc-planned-date").value,
        notes: get("oc-notes").value.trim() || null,
        items,
      });
      hideModal("modal-order-create");
      showSuccess(`Оформлено заявок: ${res.order_numbers.length} · ${res.order_numbers.join(", ")}`);
      if (createCtx.onCreated) await createCtx.onCreated();
    } catch (err) {
      showError("oc-error", err.message);
      updateCreateTotal();
    }
  });
}
