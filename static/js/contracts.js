import { api, state } from "./api.js";
import {
  get, escapeHtml, airportOptions, refresh, showSuccess, showAppError,
  fmtDateOnly, fmtMoney, hideError, hideModal, showError, showModal,
} from "./utils.js";

let contractorsList = [];
let contractsList = [];
let servicesList = [];
let currentContractCard = null;

const canEdit = () => state.user?.role_code === "accountant";

function contractStatusBadge(status) {
  if (status === "Действует") return "bg-success";
  if (status === "Не вступил в силу") return "bg-info text-dark";
  return "bg-secondary";
}

export function fillContractSelects() {
  get("cnf-airport").innerHTML = airportOptions(state.refs.airports);
}

export async function loadContracts() {
  const writable = canEdit();
  get("contracts-readonly-note").classList.toggle("d-none", writable);
  ["btn-open-contractor", "btn-open-contract"].forEach((id) =>
    get(id).classList.toggle("d-none", !writable)
  );
  document.querySelectorAll(".contracts-write-col").forEach((el) => el.classList.toggle("d-none", !writable));

  [contractorsList, contractsList, servicesList] = await Promise.all([
    api("/api/contractors"),
    api("/api/contracts"),
    api("/api/services"),
  ]);

  renderContractors();
  renderContractsTable();
}

function renderContractors() {
  const q = get("filter-contractor-q").value.trim().toLowerCase();
  const writable = canEdit();
  const filtered = contractorsList.filter((c) => `${c.name} ${c.inn} ${c.contact_info || ""}`.toLowerCase().includes(q));
  get("contractors-tbody").innerHTML = filtered.map((c) => `
    <tr>
      <td class="fw-bold">${escapeHtml(c.name)}</td>
      <td>${escapeHtml(c.inn)}</td>
      <td class="small">${escapeHtml(c.contact_info || "—")}</td>
      ${writable ? `<td class="text-end text-nowrap">
        <button class="btn btn-outline-primary btn-sm" data-edit-contractor="${c.id}">Изменить</button>
        ${c.contracts_count === 0 ? `<button class="btn btn-outline-danger btn-sm" data-del-contractor="${c.id}">Удалить</button>` : ""}
      </td>` : ""}
    </tr>`).join("") || `<tr><td colspan="${writable ? 4 : 3}" class="text-center text-muted py-3">Исполнители не найдены</td></tr>`;
}

function renderContractsTable() {
  const q = get("filter-contract-q").value.trim().toLowerCase();
  const filtered = contractsList.filter((c) => {
    const hay = `${c.contract_number} ${c.contractor_name} ${c.airport_iata} ${c.airport_city}`.toLowerCase();
    return hay.includes(q);
  });
  get("contracts-tbody").innerHTML = filtered.map((c) => `
    <tr style="cursor: pointer;" data-contract-id="${c.id}">
      <td class="fw-bold">${escapeHtml(c.contract_number)}</td>
      <td>${escapeHtml(c.contractor_name)}</td>
      <td>${escapeHtml(c.airport_iata)} (${escapeHtml(c.airport_city)})</td>
      <td class="small">${fmtDateOnly(c.start_date)} — ${fmtDateOnly(c.end_date)}</td>
      <td><span class="badge ${contractStatusBadge(c.status)}">${c.status}</span></td>
    </tr>`).join("") || `<tr><td colspan="5" class="text-center text-muted py-3">Договоры не найдены</td></tr>`;
}

async function openContractCard(contractId) {
  currentContractCard = await api(`/api/contracts/${contractId}`);
  renderContractCard();
  showModal("modal-contract-card");
}

function renderContractCard() {
  const { contract: c, tariffs } = currentContractCard;
  const canChangeContract = canEdit() && c.can_edit_or_delete;
  get("cc-title").textContent = `Договор № ${c.contract_number} (${c.status})`;
  const phone = c.contractor_contact?.match(/\+7[\d ()-]+$/)?.[0];

  const usedIds = new Set(tariffs.map((t) => t.service_id));
  const freeServices = servicesList.filter((s) => !usedIds.has(s.id));

  const tariffRows = tariffs.map((t) => `
    <tr>
      <td class="fw-semibold">${escapeHtml(t.service_name)}</td>
      <td>${escapeHtml(t.service_unit)}</td>
      <td class="text-end fw-bold">${fmtMoney(t.price)}</td>
      ${canChangeContract ? `<td class="text-end">
        <button class="btn btn-outline-danger btn-sm" data-del-tariff="${t.id}">Удалить</button>
      </td>` : ""}
    </tr>`).join("") || `<tr><td colspan="${canChangeContract ? 4 : 3}" class="text-center text-muted py-2">Тарифы ещё не добавлены</td></tr>`;

  const addTariffForm = canChangeContract && freeServices.length ? `
    <div class="border rounded p-2 bg-light mt-3">
      <div class="small fw-bold mb-2">Добавить услугу и фиксированный тариф на срок договора</div>
      <form id="cc-tariff-form" class="row g-2 align-items-end">
        <div class="col-md-6">
          <label class="form-label small mb-1">Услуга</label>
          <select id="ct-service" class="form-select form-select-sm" required>
            ${freeServices.map((s) => `<option value="${s.id}">${escapeHtml(s.name)} (${escapeHtml(s.unit)})</option>`).join("")}
          </select>
        </div>
        <div class="col-md-3">
          <label class="form-label small mb-1">Цена (₽)</label>
          <input type="number" id="ct-price" class="form-control form-control-sm" min="0.01" step="0.01" required>
        </div>
        <div class="col-md-3">
          <button type="submit" class="btn btn-primary btn-sm w-100">Добавить тариф</button>
        </div>
        <div id="ct-error" class="col-12 alert alert-danger py-1 small mb-0 d-none"></div>
      </form>
    </div>` : "";

  get("cc-body").innerHTML = `
    <div class="row g-2 mb-3 small">
      <div class="col-md-6"><div class="p-2 bg-light rounded h-100">
        <div>Исполнитель: <strong>${escapeHtml(c.contractor_name)}</strong></div>
        <div>Контакты: ${escapeHtml(phone || c.contractor_contact || "—")}</div>
      </div></div>
      <div class="col-md-6"><div class="p-2 bg-light rounded h-100">
        <div>Аэропорт: <strong>${escapeHtml(c.airport_iata)}</strong> — ${escapeHtml(c.airport_name)} (${escapeHtml(c.airport_city)})</div>
        <div>Срок действия: <strong>${fmtDateOnly(c.start_date)} — ${fmtDateOnly(c.end_date)}</strong></div>
      </div></div>
    </div>
    <h6 class="small fw-bold mb-2">Предоставляемые услуги и фиксированные тарифы</h6>
    <div class="table-responsive">
      <table class="table table-sm align-middle mb-0">
        <thead class="table-light">
          <tr><th>Услуга</th><th>Ед.</th><th class="text-end">Тариф</th>${canChangeContract ? `<th class="text-end">Действие</th>` : ""}</tr>
        </thead>
        <tbody>${tariffRows}</tbody>
      </table>
    </div>
    ${addTariffForm}
    <div id="cc-action-error" class="alert alert-danger py-2 small mt-2 d-none"></div>`;

  const actions = [];
  if (canChangeContract) {
    actions.push(`<button class="btn btn-outline-primary btn-sm" id="btn-cc-edit">Изменить реквизиты</button>`);
    actions.push(`<button class="btn btn-outline-danger btn-sm" id="btn-cc-delete">Удалить договор</button>`);
  }
  get("cc-actions").innerHTML = actions.join("");
  bindContractCardHandlers(c);
}

function bindContractCardHandlers(c) {
  const tForm = get("cc-tariff-form");
  if (tForm) {
    tForm.onsubmit = async (e) => {
      e.preventDefault();
      hideError("ct-error");
      try {
        await api(`/api/contracts/${c.id}/tariffs`, "POST", {
          service_id: Number(get("ct-service").value),
          price: Number(get("ct-price").value),
        });
        showSuccess("Тариф добавлен");
        await reloadCardAndList(c.id);
      } catch (err) {
        showError("ct-error", err.message);
      }
    };
  }

  get("cc-body").onclick = async (e) => {
    const btn = e.target.closest("button[data-del-tariff]");
    if (!btn) return;
    hideError("cc-action-error");
    try {
      await api(`/api/tariffs/${btn.dataset.delTariff}`, "DELETE");
      showSuccess("Тариф удалён");
      await reloadCardAndList(c.id);
    } catch (err) {
      showError("cc-action-error", err.message);
    }
  };

  const editBtn = get("btn-cc-edit");
  if (editBtn) {
    editBtn.onclick = () => {
      hideModal("modal-contract-card");
      openContractForm(c);
    };
  }

  const delBtn = get("btn-cc-delete");
  if (delBtn) {
    delBtn.onclick = async () => {
      if (!confirm(`Удалить неиспользованный договор № ${c.contract_number}?`)) return;
      try {
        await api(`/api/contracts/${c.id}`, "DELETE");
        hideModal("modal-contract-card");
        showSuccess("Договор удалён");
        await refresh(loadContracts);
      } catch (err) {
        showError("cc-action-error", err.message);
      }
    };
  }
}

async function reloadCardAndList(contractId) {
  currentContractCard = await api(`/api/contracts/${contractId}`);
  renderContractCard();
  await refresh(loadContracts);
}

function openContractorForm(item = null) {
  get("contractor-form").reset();
  get("ctf-id").value = item ? item.id : "";
  get("ctf-title").textContent = item ? "Редактировать исполнителя" : "Добавить исполнителя";
  if (item) {
    get("ctf-name").value = item.name;
    get("ctf-inn").value = item.inn;
    get("ctf-contact").value = item.contact_info || "";
  }
  hideError("ctf-error");
  showModal("modal-contractor-form");
}

function openContractForm(item = null) {
  get("contract-form").reset();
  get("cnf-id").value = item ? item.id : "";
  get("cnf-title").textContent = item ? `Редактировать договор № ${item.contract_number}` : "Новый договор";
  get("cnf-contractor").innerHTML = contractorsList
    .map((ct) => `<option value="${ct.id}">${escapeHtml(ct.name)}</option>`)
    .join("");

  if (item) {
    get("cnf-number").value = item.contract_number;
    get("cnf-contractor").value = item.contractor_id;
    get("cnf-airport").value = item.airport_id;
    get("cnf-start").value = item.start_date;
    get("cnf-end").value = item.end_date;
    get("cnf-notes").value = item.notes || "";
  } else {
    const y = new Date().getFullYear();
    get("cnf-start").value = `${y}-01-01`;
    get("cnf-end").value = `${y}-12-31`;
  }
  hideError("cnf-error");
  showModal("modal-contract-form");
}

export function initContracts() {
  get("filter-contractor-q").addEventListener("input", renderContractors);
  get("filter-contract-q").addEventListener("input", renderContractsTable);

  get("btn-open-contractor").addEventListener("click", () => openContractorForm());
  get("btn-open-contract").addEventListener("click", () => openContractForm());

  get("contractors-tbody").addEventListener("click", async (e) => {
    const editBtn = e.target.closest("button[data-edit-contractor]");
    if (editBtn) return openContractorForm(contractorsList.find((c) => c.id === Number(editBtn.dataset.editContractor)));
    const delBtn = e.target.closest("button[data-del-contractor]");
    if (delBtn && confirm("Удалить исполнителя?")) {
      try {
        await api(`/api/contractors/${delBtn.dataset.delContractor}`, "DELETE");
        showSuccess("Исполнитель удалён");
        await refresh(loadContracts);
      } catch (err) {
        if (err.status !== 401) showAppError(err.message);
      }
    }
  });

  get("contracts-tbody").addEventListener("click", (e) => {
    const row = e.target.closest("tr[data-contract-id]");
    if (row) openContractCard(Number(row.dataset.contractId));
  });

  get("contractor-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    hideError("ctf-error");
    const id = get("ctf-id").value;
    try {
      await api(id ? `/api/contractors/${id}` : "/api/contractors", id ? "PUT" : "POST", {
        name: get("ctf-name").value.trim(),
        inn: get("ctf-inn").value.trim(),
        contact_info: get("ctf-contact").value.trim() || null,
      });
      hideModal("modal-contractor-form");
      showSuccess(id ? "Исполнитель обновлён" : "Исполнитель добавлен");
      await refresh(loadContracts);
    } catch (err) {
      showError("ctf-error", err.message);
    }
  });

  get("contract-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    hideError("cnf-error");
    const id = get("cnf-id").value;
    try {
      await api(id ? `/api/contracts/${id}` : "/api/contracts", id ? "PUT" : "POST", {
        contract_number: get("cnf-number").value.trim(),
        contractor_id: Number(get("cnf-contractor").value),
        airport_id: Number(get("cnf-airport").value),
        start_date: get("cnf-start").value,
        end_date: get("cnf-end").value,
        notes: get("cnf-notes").value.trim() || null,
      });
      hideModal("modal-contract-form");
      showSuccess(id ? "Договор обновлён" : "Договор создан");
      await refresh(loadContracts);
    } catch (err) {
      showError("cnf-error", err.message);
    }
  });
}
