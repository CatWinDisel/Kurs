export function get(id) {
  return document.getElementById(id);
}

// Текст из базы внутри HTML не должен превращаться в разметку.
export function escapeHtml(value) {
  return String(value ?? "").replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;").replaceAll('"', "&quot;");
}

export function airportOptions(airports) {
  return airports.map((a) =>
    `<option value="${a.id}">${escapeHtml(a.iata_code)} — ${escapeHtml(a.city)}</option>`
  ).join("");
}

let errorTimer;

export function showAppError(message) {
  hideError("success-message");
  showError("app-error", message);
  clearTimeout(errorTimer);
  errorTimer = setTimeout(() => hideError("app-error"), 7000);
}

export function reasonForm(id, label, limit, action, save, required = false) {
  const actions = get(id);
  const buttons = [...actions.children];
  const form = document.createElement("form");
  form.className = "flex-grow-1";
  form.innerHTML = `
    <label class="form-label small w-100">${label}
      <input class="form-control mt-1" maxlength="${limit}">
    </label>
    <div class="text-danger small mb-2" role="alert"></div>
    <button class="btn btn-danger btn-sm" type="submit">${action}</button>
    <button class="btn btn-outline-secondary btn-sm" type="button">Назад</button>`;
  actions.replaceChildren(form);
  const input = form.querySelector("input");
  const error = form.querySelector("[role=alert]");
  input.focus();
  form.querySelector("[type=button]").onclick = () => actions.replaceChildren(...buttons);
  form.onsubmit = async (e) => {
    e.preventDefault();
    const reason = input.value.trim();
    if (required && !reason) {
      error.textContent = "Укажите причину отклонения счёта.";
      input.focus();
      return;
    }
    for (const el of form.elements) el.disabled = true;
    try {
      await save(reason);
    } catch (err) {
      error.textContent = err.message;
      for (const el of form.elements) el.disabled = false;
    }
  };
}

let messageTimer;

export function showSuccess(message) {
  hideError("app-error");
  const box = get("success-message");
  box.textContent = message;
  box.classList.remove("d-none");
  clearTimeout(messageTimer);
  messageTimer = setTimeout(() => box.classList.add("d-none"), 3000);
}

export function filterList(page, list, field, render) {
  const search = get(`filter-${page}-q`);
  search.oninput = () => {
    const text = search.value.trim().toLowerCase();
    render(list.filter((item) => item[field].toLowerCase().includes(text)));
  };
  search.oninput();
}

export async function refresh(load) {
  try {
    await load();
  } catch (err) {
    if (err.status !== 401) showAppError(`Не удалось обновить данные: ${err.message}`);
  }
}

export async function loadPartials() {
  const nodes = Array.from(document.querySelectorAll("[data-include]"));
  await Promise.all(
    nodes.map(async (el) => {
      const url = el.dataset.include;
      const resp = await fetch(url);
      if (!resp.ok) {
        throw new Error(`Не удалось загрузить фрагмент: ${url}`);
      }
      el.outerHTML = await resp.text();
    })
  );
}

export function fmtDate(iso) {
  if (!iso) return "—";
  const d = new Date(iso);
  const pad = (n) => String(n).padStart(2, "0");
  return `${pad(d.getDate())}.${pad(d.getMonth() + 1)}.${d.getFullYear()} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

export function fmtDateOnly(iso) {
  if (!iso) return "—";
  const s = String(iso).slice(0, 10);
  const [y, m, d] = s.split("-");
  return y && m && d ? `${d}.${m}.${y}` : s;
}

export function todayIso() {
  const d = new Date();
  const pad = (n) => String(n).padStart(2, "0");
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
}

export function nowMskInput() {
  return new Date(Date.now() + 3 * 3600 * 1000).toISOString().slice(0, 16);
}

const MONEY_FMT = new Intl.NumberFormat("ru-RU", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const QTY_FMT = new Intl.NumberFormat("ru-RU", { minimumFractionDigits: 0, maximumFractionDigits: 3 });

export function fmtMoney(val) {
  if (val === null || val === undefined) return "—";
  return `${MONEY_FMT.format(Number(val))} ₽`;
}

export function fmtQty(val) {
  if (val === null || val === undefined) return "—";
  return QTY_FMT.format(Number(val));
}

export function fmtSignedMoney(val) {
  const n = Number(val || 0);
  return `${n > 0 ? "+" : ""}${fmtMoney(n)}`;
}

export function orderStatusBadge(status) {
  if (status === "Завершена") return "bg-success";
  if (status === "Выполнена") return "bg-primary";
  if (status === "Отменена") return "bg-secondary";
  return "bg-warning text-dark";
}

export function showModal(id) {
  bootstrap.Modal.getOrCreateInstance(get(id)).show();
}

export function hideModal(id) {
  bootstrap.Modal.getInstance(get(id))?.hide();
}

export function showError(id, message) {
  const box = get(id);
  box.textContent = message;
  box.classList.remove("d-none");
}

export function hideError(id) {
  get(id).classList.add("d-none");
}

// Количество, тариф и сумма занимают одни и те же столбцы в обеих строках.
export function amountCells(label, qty, price, amount) {
  return `<th scope="row" class="text-nowrap fw-normal text-muted">${label}</th>
    <td class="text-end text-nowrap">${fmtQty(qty)}</td>
    <td class="text-end text-nowrap">${fmtMoney(price)}</td>
    <td class="text-end text-nowrap fw-semibold">${fmtMoney(amount)}</td>`;
}
