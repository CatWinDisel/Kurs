export const state = {
  token: null,
  user: null,
  refs: null,
  flights: [],
};

export async function api(url, method = "GET", data) {
  const headers = {};
  if (state.token) headers["X-Token"] = state.token;
  if (data !== undefined) headers["Content-Type"] = "application/json";

  const response = await fetch(url, { method, headers, body: JSON.stringify(data) });
  const result = await response.json().catch(() => null);
  if (!response.ok) {
    if (response.status === 401 && state.token && url !== "/api/auth/login") {
      window.location.replace("/");
    }
    const error = new Error(result?.detail || "Ошибка запроса");
    error.status = response.status;
    throw error;
  }
  if (result === null) throw new Error("Сервер вернул некорректный ответ");
  return result;
}
