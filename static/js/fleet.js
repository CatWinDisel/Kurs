import { api } from "./api.js";
import { get, filterList, escapeHtml } from "./utils.js";

export async function loadAircrafts() {
  const list = await api("/api/aircrafts");
  filterList("fleet", list, "tail_number", renderFleet);
}

function renderFleet(list) {
  const tbody = get("fleet-tbody");
  tbody.innerHTML = list.map((ac) => {
    const badgeClass = ac.status === "Готов к вылету" ? "bg-success" : "bg-danger";

    const loc = ac.current_airport
      ? `${escapeHtml(ac.current_airport.iata_code)} (${escapeHtml(ac.current_airport.city)})`
      : `<span class="badge bg-info text-dark">В полёте</span>`;

    return `
      <tr>
        <td class="fw-bold">${escapeHtml(ac.tail_number)}</td>
        <td>${escapeHtml(ac.aircraft_type.name)}</td>
        <td>${loc}</td>
        <td><span class="badge ${badgeClass}">${escapeHtml(ac.status)}</span></td>
      </tr>`;
  }).join("") || `<tr><td colspan="4" class="text-center text-muted py-3">Самолёты не найдены</td></tr>`;
}
