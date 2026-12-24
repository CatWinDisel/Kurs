import { api, state } from "./api.js";
import { get, refresh, hideError, showError } from "./utils.js";
import { fillFlightSelects, loadFlights } from "./flights.js";
import { loadAircrafts } from "./fleet.js";
import { loadCrew } from "./crew.js";
import { loadTechnicalControl } from "./tech-control.js";
import { loadOrders } from "./orders.js";
import { fillContractSelects, loadContracts } from "./contracts.js";
import { loadInvoices } from "./invoices.js";
import { loadReports } from "./reports.js";

const PAGE_LOADERS = {
  flights: loadFlights,
  fleet: loadAircrafts,
  crew: loadCrew,
  "tech-control": loadTechnicalControl,
  orders: loadOrders,
  contracts: loadContracts,
  invoices: loadInvoices,
  reports: loadReports,
};

function switchPage(page) {
  document.querySelectorAll("#main-nav .nav-link").forEach((link) => {
    link.classList.toggle("active", link.dataset.page === page);
  });
  document.querySelectorAll(".app-page").forEach((sec) => {
    sec.classList.add("d-none");
  });
  get(`page-${page}`).classList.remove("d-none");

  refresh(PAGE_LOADERS[page]);
}

function enterApp() {
  get("user-fullname").textContent = state.user.full_name;
  get("user-role").textContent = state.user.airport
    ? `${state.user.role} · ${state.user.airport.iata_code}`
    : state.user.role;

  const dispatcher = state.user.role_code === "dispatcher";
  const tech = state.user.role_code === "tech";
  const ground = state.user.role_code === "ground";
  const accountant = state.user.role_code === "accountant";
  const allowedPages = {
    flights: dispatcher || ground || tech,
    fleet: dispatcher || tech,
    crew: dispatcher,
    "tech-control": tech,
    orders: ground || accountant,
    contracts: accountant || ground,
    invoices: accountant,
    reports: accountant,
  };

  let firstPage = null;
  document.querySelectorAll("#main-nav .nav-link").forEach((link) => {
    const page = link.dataset.page;
    const isAllowed = Boolean(allowedPages[page]);
    link.parentElement.classList.toggle("d-none", !isAllowed);
    if (isAllowed && !firstPage) {
      firstPage = page;
    }
  });

  get("btn-open-create-flight").classList.toggle("d-none", !dispatcher);

  fillFlightSelects();
  fillContractSelects();

  get("login-screen").classList.add("d-none");
  get("app-shell").classList.remove("d-none");

  if (firstPage) {
    switchPage(firstPage);
  }
}

export function initAuth() {
  get("login-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    hideError("login-error");

    try {
      const res = await api("/api/auth/login", "POST", {
        login: get("login-input").value.trim(),
        password: get("password-input").value,
      });
      state.token = res.token;
      state.user = res.user;
      state.refs = await api("/api/references");
      enterApp();
    } catch (err) {
      showError("login-error", err.message);
    }
  });

  get("logout-btn").addEventListener("click", async () => {
    try { await api("/api/auth/logout", "POST"); } catch {}
    get("success-message").classList.add("d-none");
    state.token = null;
    state.user = null;
    state.refs = null;
    state.flights = [];
    get("password-input").value = "";
    hideError("login-error");
    get("app-shell").classList.add("d-none");
    get("login-screen").classList.remove("d-none");
  });

  document.querySelectorAll("#main-nav .nav-link").forEach((link) => {
    link.addEventListener("click", (e) => {
      e.preventDefault();
      switchPage(link.dataset.page);
    });
  });
}
