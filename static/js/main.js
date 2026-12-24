import { loadPartials, showAppError } from "./utils.js";
import { initAuth } from "./auth.js";
import { initFlights } from "./flights.js";
import { initTechnicalControl } from "./tech-control.js";
import { initOrders } from "./orders.js";
import { initContracts } from "./contracts.js";
import { initInvoices } from "./invoices.js";
import { initReports } from "./reports.js";

async function bootstrapApp() {
  await loadPartials();
  initAuth();
  initFlights();
  initTechnicalControl();
  initOrders();
  initContracts();
  initInvoices();
  initReports();
}

bootstrapApp().catch((err) => showAppError(err.message));
