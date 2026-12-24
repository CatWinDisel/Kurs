import { api } from "./api.js";
import {
  get, escapeHtml, fmtDate, fmtDateOnly, fmtMoney, fmtSignedMoney,
  todayIso, hideError, showError,
} from "./utils.js";

export function loadReports() {
  if (!get("rep-from").value) {
    const today = todayIso();
    get("rep-from").value = `${today.slice(0, 4)}-01-01`;
    get("rep-to").value = today;
  }
}

function sumBy(rows, key) {
  return rows.reduce((s, r) => s + Number(r[key] || 0), 0);
}

function buildTable(headers, bodyHtml, footerHtml, emptyText) {
  return `
    <table class="table table-sm table-hover mb-0">
      <thead class="table-light"><tr>${headers}</tr></thead>
      <tbody>${bodyHtml || `<tr><td colspan="10" class="text-center text-muted py-3">${emptyText}</td></tr>`}</tbody>
      ${footerHtml ? `<tfoot class="table-light fw-bold">${footerHtml}</tfoot>` : ""}
    </table>`;
}

async function runReport() {
  hideError("rep-error");
  const type = get("rep-type").value;
  const params = new URLSearchParams({ date_from: get("rep-from").value, date_to: get("rep-to").value });

  try {
    const rows = await api(`/api/reports/${type}?${params}`);
    let tableHtml = "";

    if (type === "ground") {
      const sumPlan = sumBy(rows, "planned_total");
      const sumFact = sumBy(rows, "actual_total");
      const sumDev = sumFact - sumPlan;
      tableHtml = buildTable(
        `<th>Рейс</th><th>Маршрут</th><th>Вылет</th><th>Статус</th><th class="text-end">Заявок</th><th class="text-end">План</th><th class="text-end">Факт</th><th class="text-end">Отклонение</th>`,
        rows.map((r) => `
          <tr>
            <td class="fw-bold">${escapeHtml(r.flight_number)}</td>
            <td>${escapeHtml(r.departure_iata)} (${escapeHtml(r.departure_city)}) → ${escapeHtml(r.arrival_iata)} (${escapeHtml(r.arrival_city)})</td>
            <td>${fmtDate(r.scheduled_departure)}</td>
            <td>${escapeHtml(r.flight_status)}</td>
            <td class="text-end">${r.orders_count}</td>
            <td class="text-end">${fmtMoney(r.planned_total)}</td>
            <td class="text-end fw-semibold">${fmtMoney(r.actual_total)}</td>
            <td class="text-end ${Number(r.deviation) > 0 ? "text-danger" : "text-success"}">${fmtSignedMoney(r.deviation)}</td>
          </tr>`).join(""),
        rows.length ? `<tr><td colspan="5" class="text-end">Итого:</td><td class="text-end">${fmtMoney(sumPlan)}</td><td class="text-end">${fmtMoney(sumFact)}</td><td class="text-end">${fmtSignedMoney(sumDev)}</td></tr>` : "",
        "Данных за выбранный период нет",
      );
    } else if (type === "contractors") {
      const sumOrders = sumBy(rows, "orders_count");
      const sumAll = sumBy(rows, "actual_total");
      tableHtml = buildTable(
        `<th>Исполнитель</th><th class="text-end">Договоров</th><th class="text-end">Заявок</th><th class="text-end">Итого принято</th>`,
        rows.map((r) => `
          <tr>
            <td class="fw-bold">${escapeHtml(r.contractor_name)}</td>
            <td class="text-end">${r.contracts_count}</td>
            <td class="text-end">${r.orders_count}</td>
            <td class="text-end fw-bold">${fmtMoney(r.actual_total)}</td>
          </tr>`).join(""),
        rows.length ? `<tr><td colspan="2" class="text-end">Итого:</td><td class="text-end">${sumOrders}</td><td class="text-end">${fmtMoney(sumAll)}</td></tr>` : "",
        "Данных за выбранный период нет",
      );
    } else {
      const sumExp = sumBy(rows, "expected_total");
      const sumBil = sumBy(rows, "billed_total");
      const sumDiff = sumBil - sumExp;
      tableHtml = buildTable(
        `<th>№ счёта</th><th>Дата</th><th>Исполнитель / Договор</th><th>Период</th><th>Статус</th><th class="text-end">Расчёт АИС</th><th class="text-end">По счёту</th><th class="text-end">Разница</th><th>Причина отклонения</th>`,
        rows.map((r) => `
          <tr class="${r.has_discrepancies ? "table-warning" : ""}">
            <td class="fw-bold">${escapeHtml(r.invoice_number)}</td>
            <td>${fmtDateOnly(r.invoice_date)}</td>
            <td>${escapeHtml(r.contractor_name)}<br><small class="text-muted">№ ${escapeHtml(r.contract_number)}</small></td>
            <td class="small">${fmtDateOnly(r.period_start)} — ${fmtDateOnly(r.period_end)}</td>
            <td>${escapeHtml(r.status)}</td>
            <td class="text-end">${fmtMoney(r.expected_total)}</td>
            <td class="text-end">${fmtMoney(r.billed_total)}</td>
            <td class="text-end fw-bold ${Number(r.diff_total) !== 0 ? "text-danger" : "text-success"}">${fmtSignedMoney(r.diff_total)}</td>
            <td class="small">${escapeHtml(r.rejection_reason || "—")}</td>
          </tr>`).join(""),
        rows.length ? `<tr><td colspan="5" class="text-end">Итого:</td><td class="text-end">${fmtMoney(sumExp)}</td><td class="text-end">${fmtMoney(sumBil)}</td><td class="text-end">${fmtSignedMoney(sumDiff)}</td><td></td></tr>` : "",
        "Счетов за выбранный период нет",
      );
    }

    get("rep-table-wrap").innerHTML = tableHtml;
  } catch (err) {
    showError("rep-error", err.message);
  }
}

export function initReports() {
  get("report-form").addEventListener("change", () => {
    get("rep-table-wrap").replaceChildren();
    hideError("rep-error");
  });
  get("report-form").addEventListener("submit", (e) => {
    e.preventDefault();
    runReport();
  });
}
