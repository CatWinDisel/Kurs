import { api } from "./api.js";
import { get, filterList, escapeHtml } from "./utils.js";

export async function loadCrew() {
  const list = await api("/api/crew");
  filterList("crew", list, "full_name", renderCrew);
}

function renderCrew(list) {
  const tbody = get("crew-tbody");
  tbody.innerHTML = list.map((c) => `
    <tr>
      <td class="fw-bold">${escapeHtml(c.full_name)}</td>
      <td>${escapeHtml(c.position)}</td>
      <td class="small">${escapeHtml(c.qualification_names.join(", ") || "—")}</td>
    </tr>`).join("") || `<tr><td colspan="3" class="text-center text-muted py-3">Сотрудники не найдены</td></tr>`;
}
