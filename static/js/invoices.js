import { api } from "./api.js";
import {
  get, reasonForm, escapeHtml, amountCells, refresh, showSuccess, fmtDateOnly, fmtMoney, fmtSignedMoney,
  fmtQty, todayIso, hideError, hideModal, showError, showModal,
} from "./utils.js";
import { openOrderCard } from "./orders.js";

let allInvoices = [];
let contractsCache = [];
let servicesCache = [];
let currentInvoiceCard = null;

function invStatusBadge(status) {
  if (status === "Согласован") return "bg-success";
  if (status === "Отклонён") return "bg-danger";
  return "bg-warning text-dark";
}

function diffTextClass(diff) {
  const n = Number(diff || 0);
  if (n > 0) return "text-danger fw-bold";
  if (n < 0) return "text-primary fw-bold";
  return "text-success";
}

export async function loadInvoices() {
  get("btn-open-invoice-create").disabled = true;
  [allInvoices, contractsCache, servicesCache] = await Promise.all([
    api("/api/invoices"),
    api("/api/contracts"),
    api("/api/services"),
  ]);
  get("btn-open-invoice-create").disabled = false;
  renderInvoices();
}

function renderInvoices() {
  const q = get("filter-inv-q").value.trim().toLowerCase();

  const filtered = allInvoices.filter((i) => {
    const hay = `${i.invoice_number} ${i.contract_number} ${i.contractor_name} ${i.airport_iata}`.toLowerCase();
    return hay.includes(q);
  });

  get("invoices-tbody").innerHTML = filtered.map((i) => `
    <tr class="${i.has_discrepancies && i.status === "На проверке" ? "table-warning" : ""}" style="cursor: pointer;" data-invoice-id="${i.id}">
      <td class="fw-bold">${escapeHtml(i.invoice_number)}</td>
      <td>${fmtDateOnly(i.invoice_date)}</td>
      <td>${escapeHtml(i.contractor_name)}</td>
      <td>${fmtDateOnly(i.period_start)} — ${fmtDateOnly(i.period_end)}</td>
      <td class="text-end">${fmtMoney(i.expected_total)}</td>
      <td class="text-end">${fmtMoney(i.billed_total)}</td>
      <td class="text-end ${diffTextClass(i.diff_total)}">
        ${fmtSignedMoney(i.diff_total)}
        ${i.has_discrepancies ? `<div class="small fw-normal text-danger">расхождений: ${i.discrepancy_rows}</div>` : ""}
      </td>
      <td><span class="badge ${invStatusBadge(i.status)}">${i.status}</span></td>
    </tr>`).join("") || `<tr><td colspan="8" class="text-center text-muted py-3">Счета не найдены</td></tr>`;
}

// --- Форма регистрации нового счёта ---
function openInvoiceForm(prefill = null) {
  get("invoice-form").reset();
  hideError("invf-error");
  get("invf-items-tbody").innerHTML = "";

  get("invf-contract").innerHTML = contractsCache.map((c) =>
    `<option value="${c.id}">${escapeHtml(c.contract_number)} — ${escapeHtml(c.contractor_name)} (${escapeHtml(c.airport_iata)}, ${c.status})</option>`
  ).join("");

  const today = todayIso();
  get("invf-date").value = today;
  if (prefill) {
    get("invf-contract").value = prefill.contract_id;
    get("invf-pstart").value = prefill.period_start;
    get("invf-pend").value = prefill.period_end;
  } else {
    get("invf-pstart").value = `${today.slice(0, 8)}01`;
    get("invf-pend").value = today;
  }

  updateInvoiceFormTotal();
  showModal("modal-invoice-form");
}

function addInvoiceItemRow() {
  const tr = document.createElement("tr");
  const selectedSvc = servicesCache[0];
  const opts = servicesCache.map((s) =>
    `<option value="${s.id}" data-unit="${escapeHtml(s.unit)}">${escapeHtml(s.name)} (${escapeHtml(s.unit)})</option>`
  ).join("");
  tr.innerHTML = `
    <td><select class="form-select form-select-sm ii-service" required>${opts}</select></td>
    <td class="small text-muted ii-unit-cell">${escapeHtml(selectedSvc?.unit || "")}</td>
    <td><input type="number" class="form-control form-control-sm ii-qty" min="0.001" step="0.001" value="1" required></td>
    <td><input type="number" class="form-control form-control-sm ii-price" min="0" step="0.01" required></td>
    <td class="text-end small fw-bold ii-sum">—</td>
    <td class="text-end"><button type="button" class="btn btn-sm btn-outline-danger ii-del">×</button></td>`;

  get("invf-items-tbody").appendChild(tr);
  updateInvoiceFormTotal();
}

function updateInvoiceFormTotal() {
  let total = 0;
  for (const tr of get("invf-items-tbody").querySelectorAll("tr")) {
    const sum = Math.round(Number(tr.querySelector(".ii-qty")?.value || 0) * Number(tr.querySelector(".ii-price")?.value || 0) * 100) / 100;
    total += sum;
    tr.querySelector(".ii-sum").textContent = fmtMoney(sum);
  }
  get("invf-total").textContent = fmtMoney(total);
}

// --- Карточка счёта и таблица сверки ---
export async function openInvoiceCard(invoiceId) {
  currentInvoiceCard = await api(`/api/invoices/${invoiceId}`);
  renderInvoiceCard();
  showModal("modal-invoice-card");
}

function renderInvoiceCard() {
  const card = currentInvoiceCard;
  const inv = card.invoice;
  get("invc-title").textContent = `Счёт № ${inv.invoice_number} (${inv.status})`;

  const recRows = card.reconciliation.map((r) => {
    const ok = r.match_status === "Совпадает";
    const unit = escapeHtml(r.unit);
    const qtyDiff = Number(r.diff_qty);
    return `
      <tbody class="border-top">
        <tr>
          <th scope="rowgroup" rowspan="2" class="text-break">${escapeHtml(r.service_name)} <span class="fw-normal text-muted">(${unit})</span></th>
          ${amountCells("АИС", r.expected_qty, r.expected_price, r.expected_amount)}
          <td rowspan="2" class="ps-3">
            <div class="${ok ? "text-success" : "text-danger"} fw-semibold">${escapeHtml(r.match_status)}</div>
            ${qtyDiff ? `<span class="text-nowrap me-2">${qtyDiff > 0 ? "+" : ""}${fmtQty(qtyDiff)} ${unit}</span>` : ""}
            ${!ok ? `<span class="text-nowrap ${diffTextClass(r.diff_amount)}">${fmtSignedMoney(r.diff_amount)}</span>` : ""}
          </td>
        </tr>
        <tr class="${ok ? "" : "table-warning"}">
          ${amountCells("Счёт", r.billed_qty, r.billed_price, r.billed_amount)}
        </tr>
      </tbody>`;
  }).join("") || `<tbody><tr><td colspan="6" class="text-center text-muted">Нет данных для сверки</td></tr></tbody>`;

  const sourceOrdersHtml = card.source_orders.map((o) => `
      <tr>
        <td><a href="#" class="fw-bold" data-open-order="${o.id}">${escapeHtml(o.order_number)}</a></td>
        <td>${fmtDateOnly(o.performed_at)}</td>
        <td>${escapeHtml(o.acceptance_doc_number)}</td>
        <td>Рейс ${escapeHtml(o.flight_number)}</td>
        <td class="text-end fw-semibold">${fmtMoney(o.actual_total)}</td>
      </tr>`).join("") || `<tr><td colspan="5" class="text-center text-muted py-2">За выбранный период нет завершённых заявок по этому договору</td></tr>`;

  get("invc-body").innerHTML = `
    <div class="row g-2 mb-3 small">
      <div class="col-md-6"><div class="p-2 bg-light rounded h-100">
        <div>Исполнитель: <strong>${escapeHtml(inv.contractor_name)}</strong></div>
        <div>Договор: <strong>№ ${escapeHtml(inv.contract_number)}</strong></div>
        <div>Расчётный период: <strong>${fmtDateOnly(inv.period_start)} — ${fmtDateOnly(inv.period_end)}</strong></div>
        <div>Дата счёта: ${fmtDateOnly(inv.invoice_date)}</div>
      </div></div>
      <div class="col-md-6"><div class="p-2 bg-light rounded h-100">
        <div>Расчёт АИС: <strong>${fmtMoney(inv.expected_total)}</strong></div>
        <div>По счёту: <strong>${fmtMoney(inv.billed_total)}</strong></div>
        <div>Разница: <strong class="${diffTextClass(inv.diff_total)}">${fmtSignedMoney(inv.diff_total)}</strong></div>
        ${inv.rejection_reason ? `<div class="text-danger mt-1">Причина отклонения: ${escapeHtml(inv.rejection_reason)}</div>` : ""}
      </div></div>
    </div>
    <h6 class="small fw-bold mb-2">Сверка по услугам</h6>
    <div class="table-responsive mb-3">
      <table class="table small align-middle mb-0">
        <thead class="table-light">
          <tr>
            <th>Услуга</th><th>Источник</th><th class="text-end">Количество</th>
            <th class="text-end">Тариф</th><th class="text-end">Сумма</th>
            <th class="ps-3">Результат сверки</th>
          </tr>
        </thead>
        ${recRows}
      </table>
    </div>
    <h6 class="small fw-bold mb-2">Подтверждающие заявки (${card.source_orders.length})</h6>
    <div class="table-responsive">
      <table class="table table-sm table-hover align-middle mb-0">
        <thead class="table-light">
          <tr><th>№ заявки</th><th>Дата услуги</th><th>Документ приёмки</th><th>Основание</th><th class="text-end">Сумма</th></tr>
        </thead>
        <tbody>${sourceOrdersHtml}</tbody>
      </table>
    </div>
    <div id="invc-error" class="alert alert-danger py-2 small mt-2 d-none"></div>`;

  get("invc-body").onclick = (e) => {
    const a = e.target.closest("a[data-open-order]");
    if (!a) return;
    e.preventDefault();
    get("modal-invoice-card").addEventListener("hidden.bs.modal", async () => {
      try {
        await openOrderCard(Number(a.dataset.openOrder), loadInvoices);
        get("modal-order-card").addEventListener("hidden.bs.modal", () => refresh(() => openInvoiceCard(inv.id)), { once: true });
      } catch (err) {
        showModal("modal-invoice-card");
        showError("invc-error", err.message);
      }
    }, { once: true });
    hideModal("modal-invoice-card");
  };

  const actions = [];
  if (inv.status === "На проверке") {
    actions.push(`<button class="btn btn-success btn-sm" id="btn-inv-approve" ${inv.has_discrepancies ? "disabled" : ""}>Согласовать</button>`);
    actions.push(`<button class="btn btn-danger btn-sm" id="btn-inv-reject">Отклонить</button>`);
  } else if (inv.status === "Отклонён") {
    actions.push(`<button class="btn btn-primary btn-sm" id="btn-inv-new">Зарегистрировать новый счёт</button>`);
  }
  get("invc-actions").innerHTML = actions.join("");
  bindInvoiceCardActions(inv);
}

async function reloadInvoiceCard(invoiceId) {
  currentInvoiceCard = await api(`/api/invoices/${invoiceId}`);
  renderInvoiceCard();
  await refresh(loadInvoices);
}

function bindInvoiceCardActions(inv) {
  const approveBtn = get("btn-inv-approve");
  if (approveBtn) {
    approveBtn.onclick = async () => {
      if (!confirm(`Согласовать счёт № ${inv.invoice_number}? Корректировка приёмки за этот период будет заблокирована.`)) return;
      hideError("invc-error");
      try {
        await api(`/api/invoices/${inv.id}/review`, "POST", { decision: "Согласован" });
        showSuccess(`Счёт № ${inv.invoice_number} согласован`);
        await reloadInvoiceCard(inv.id);
      } catch (err) {
        showError("invc-error", err.message);
      }
    };
  }

  const rejectBtn = get("btn-inv-reject");
  if (rejectBtn) {
    rejectBtn.onclick = () => reasonForm("invc-actions", "Причина отклонения счёта", 500,
      "Отклонить счёт", async (reason) => {
        await api(`/api/invoices/${inv.id}/review`, "POST", { decision: "Отклонён", rejection_reason: reason });
        showSuccess(`Счёт № ${inv.invoice_number} отклонён`);
        await reloadInvoiceCard(inv.id);
      }, true);
  }

  const newBtn = get("btn-inv-new");
  if (newBtn) {
    newBtn.onclick = () => {
      hideModal("modal-invoice-card");
      openInvoiceForm(inv);
    };
  }
}

export function initInvoices() {
  get("filter-inv-q").addEventListener("input", renderInvoices);
  get("btn-open-invoice-create").addEventListener("click", () => openInvoiceForm());

  get("invoices-tbody").addEventListener("click", (e) => {
    const row = e.target.closest("tr[data-invoice-id]");
    if (row) openInvoiceCard(Number(row.dataset.invoiceId));
  });

  get("btn-invf-add-service").addEventListener("click", addInvoiceItemRow);

  const tbody = get("invf-items-tbody");
  tbody.addEventListener("change", (e) => {
    if (e.target.classList.contains("ii-service")) {
      const opt = e.target.selectedOptions[0];
      e.target.closest("tr").querySelector(".ii-unit-cell").textContent = opt?.dataset.unit || "";
    }
    updateInvoiceFormTotal();
  });
  tbody.addEventListener("input", updateInvoiceFormTotal);
  tbody.addEventListener("click", (e) => {
    const del = e.target.closest(".ii-del");
    if (del) {
      del.closest("tr").remove();
      updateInvoiceFormTotal();
    }
  });

  get("invoice-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    hideError("invf-error");
    const rows = Array.from(tbody.querySelectorAll("tr"));
    if (!rows.length) return showError("invf-error", "Добавьте хотя бы одну позицию счёта.");

    const items = rows.map((tr) => ({
      service_id: Number(tr.querySelector(".ii-service").value),
      billed_qty: Number(tr.querySelector(".ii-qty").value),
      billed_price: Number(tr.querySelector(".ii-price").value),
    }));

    try {
      const res = await api("/api/invoices", "POST", {
        invoice_number: get("invf-number").value.trim(),
        invoice_date: get("invf-date").value,
        contract_id: Number(get("invf-contract").value),
        period_start: get("invf-pstart").value,
        period_end: get("invf-pend").value,
        notes: get("invf-notes").value.trim() || null,
        items,
      });
      hideModal("modal-invoice-form");
      showSuccess("Счёт зарегистрирован");
      await refresh(loadInvoices);
      if (res.id) await openInvoiceCard(res.id);
    } catch (err) {
      showError("invf-error", err.message);
    }
  });
}
