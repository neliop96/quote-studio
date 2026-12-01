(function (root) {
  function value(value) {
    return String(value ?? "").trim();
  }

  function normalize(valueToNormalize) {
    return value(valueToNormalize).toLocaleLowerCase();
  }

  function productText(product) {
    return [
      product.part,
      product.description,
      product.manufacturer,
      product.supplier,
      product.category,
      product.subcategory,
    ]
      .map(normalize)
      .join(" ");
  }

  function searchProducts(products, query, limit = Infinity) {
    const tokens = normalize(query).split(/\s+/).filter(Boolean);
    const matches = (products || []).filter((product) => {
      const haystack = productText(product);
      return tokens.every((token) => haystack.includes(token));
    });
    const first = tokens[0] || "";
    return matches
      .sort((a, b) => {
        const aStarts = normalize(a.part).startsWith(first) ? 0 : 1;
        const bStarts = normalize(b.part).startsWith(first) ? 0 : 1;
        return aStarts - bStarts || value(a.part).localeCompare(value(b.part));
      })
      .slice(0, limit);
  }

  function values(products, field, category = "") {
    return [
      ...new Set(
        (products || [])
          .filter((product) => !category || value(product.category) === value(category))
          .map((product) => value(product[field]))
          .filter(Boolean),
      ),
    ].sort((a, b) => a.localeCompare(b));
  }

  function categories(products) {
    return values(products, "category");
  }

  function subcategories(products, category) {
    return values(products, "subcategory", category);
  }

  function filterProducts(products, { query = "", category = "", subcategory = "" } = {}) {
    return searchProducts(products, query).filter(
      (product) =>
        (!category || value(product.category) === value(category)) &&
        (!subcategory || value(product.subcategory) === value(subcategory)),
    );
  }

  function escapeHtml(input) {
    return String(input ?? "").replace(
      /[&<>"']/g,
      (character) =>
        ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[character],
    );
  }

  function detailsHtml(product, { clearLabel = "Clear selection" } = {}) {
    if (!product) return "";
    const fields = [
      ["Part number", product.part],
      ["Description", product.description],
      ["Manufacturer", product.manufacturer],
      ["Category", product.category],
      ["Subcategory", product.subcategory],
    ];
    const details = fields
      .map(
        ([label, fieldValue]) =>
          `<span><b>${escapeHtml(label)}:</b> ${escapeHtml(value(fieldValue) || "—")}</span>`,
      )
      .join("");
    return `<div class="product-selection-detail-grid">${details}</div><button type="button" class="product-selection-clear">${escapeHtml(clearLabel)}</button>`;
  }

  function createPicker({
    inputId,
    resultsId,
    detailsId,
    getProducts,
    onSelect,
    onCreate,
    canCreate = () => false,
    createLabel = "+ Add New Product",
    emptyMessage = "No matching product found.",
  }) {
    const input = document.getElementById(inputId);
    const results = document.getElementById(resultsId);
    const details = document.getElementById(detailsId);
    let selected = null;

    function hideResults() {
      results.classList.add("hidden");
      input.setAttribute("aria-expanded", "false");
    }

    function renderDetails() {
      details.innerHTML = selected ? detailsHtml(selected) : "";
      details.classList.toggle("hidden", !selected);
    }

    function renderResults() {
      const query = input.value.trim();
      if (!query) {
        hideResults();
        return;
      }
      const matches = searchProducts(getProducts(), query, 20);
      results.innerHTML =
        matches
          .map(
            (product) =>
              `<button type="button" class="suggestion-option product-selection-option" role="option" data-product-id="${escapeHtml(product.id)}"><strong>${escapeHtml(product.part)}</strong> — ${escapeHtml(product.description)}<small>${escapeHtml([product.manufacturer, product.category, product.subcategory].filter(Boolean).join(" · "))}</small></button>`,
          )
          .join("") +
        (matches.length ? "" : `<div class="muted product-selection-empty">${escapeHtml(emptyMessage)}</div>`) +
        (canCreate() ? `<button type="button" class="suggestion-option product-selection-create" data-product-create>${escapeHtml(createLabel)}</button>` : "");
      results.classList.remove("hidden");
      input.setAttribute("aria-expanded", "true");
    }

    function select(product) {
      selected = product;
      input.value = "";
      hideResults();
      renderDetails();
      onSelect(product);
    }

    input.addEventListener("input", () => {
      if (selected) {
        selected = null;
        renderDetails();
        onSelect(null);
      }
      renderResults();
    });
    input.addEventListener("focus", () => {
      if (input.value.trim()) renderResults();
    });
    input.addEventListener("keydown", (event) => {
      if (event.key === "Escape") hideResults();
      if (event.key === "Enter") event.preventDefault();
    });
    results.addEventListener("click", (event) => {
      const option = event.target.closest("[data-product-id]");
      if (option) {
        const product = getProducts().find((entry) => String(entry.id) === option.dataset.productId);
        if (product) select(product);
        return;
      }
      if (event.target.closest("[data-product-create]")) onCreate?.();
    });
    details.addEventListener("click", (event) => {
      if (!event.target.closest(".product-selection-clear")) return;
      selected = null;
      renderDetails();
      onSelect(null);
    });
    document.addEventListener("click", (event) => {
      if (!input.parentElement.contains(event.target) && !results.contains(event.target)) hideResults();
    });

    return {
      clear() {
        selected = null;
        input.value = "";
        hideResults();
        renderDetails();
      },
      refresh() {
        if (input.value.trim()) renderResults();
      },
      setSelected(product) {
        selected = product || null;
        renderDetails();
      },
    };
  }

  const api = Object.freeze({
    categories,
    createPicker,
    detailsHtml,
    filterProducts,
    normalize,
    searchProducts,
    subcategories,
    values,
  });
  root.ProductSelection = api;
  if (typeof module === "object" && module.exports) module.exports = api;
})(typeof window === "undefined" ? globalThis : window);
