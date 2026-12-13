// Admin › People: filter the list by text and by kind (admins, invited, turned off), and
// open a person by clicking anywhere on their row.

export function wirePeopleList() {
  const tools = document.querySelector("[data-people-filter]");
  if (!tools) return;
  const table = document.querySelector("table.people");
  const rows = [...table.querySelectorAll("tbody tr")];
  const text = tools.querySelector("[data-filter-text]");
  const empty = document.querySelector("[data-filter-empty]");
  const buttons = tools.querySelectorAll("[data-filter]");
  let filter = "all";

  const matches = (row) => filter === "all"
    || (filter === "admins" && (row.dataset.role === "admin" || row.dataset.role === "owner"))
    || row.dataset.status === filter;

  function apply() {
    const query = text.value.trim().toLowerCase();
    let shown = 0;
    for (const row of rows) {
      const visible = matches(row) && (!query || row.dataset.search.toLowerCase().includes(query));
      row.hidden = !visible;
      if (visible) shown++;
    }
    empty.hidden = shown > 0;
  }

  text.addEventListener("input", apply);
  buttons.forEach((button) => button.addEventListener("click", () => {
    filter = button.dataset.filter;
    buttons.forEach((b) => b.setAttribute("aria-pressed", String(b === button)));
    apply();
  }));

  table.addEventListener("click", (event) => {
    if (event.target.closest("a, button")) return;
    const row = event.target.closest("tr[data-href]");
    if (row) location.href = row.dataset.href;
  });
}
