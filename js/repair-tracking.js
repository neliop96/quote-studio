(function (root, factory) {
  const logic = factory();
  if (typeof module === "object" && module.exports) module.exports = logic;
  if (root) root.RepairTrackingLogic = logic;
})(typeof window === "undefined" ? globalThis : window, function () {
  const STATUSES = [
    "sent",
    "in_repair",
    "received",
    "returned_unrepaired",
    "beyond_repair",
    "cancelled",
  ];
  const OUTSTANDING = new Set(["sent", "in_repair"]);
  const COMPLETED = new Set(["received", "returned_unrepaired", "beyond_repair", "cancelled"]);
  const RETURNED = new Set(["received", "returned_unrepaired"]);
  const STATUS_LABELS = {
    sent: "Sent",
    in_repair: "In repair",
    received: "Received",
    returned_unrepaired: "Returned unrepaired",
    beyond_repair: "Beyond repair",
    cancelled: "Cancelled",
  };

  function parseDate(value) {
    const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(value ?? ""));
    if (!match) return null;
    const [, yearText, monthText, dayText] = match;
    const year = Number(yearText);
    const month = Number(monthText);
    const day = Number(dayText);
    const parsed = new Date(Date.UTC(year, month - 1, day));
    return parsed.getUTCFullYear() === year &&
      parsed.getUTCMonth() === month - 1 &&
      parsed.getUTCDate() === day
      ? parsed
      : null;
  }

  function turnaroundDays(dateSent, dateReceived) {
    const sent = parseDate(dateSent);
    const received = parseDate(dateReceived);
    if (!sent || !received || received < sent) return null;
    return Math.round((received - sent) / 86400000);
  }

  function formatDate(value) {
    const parsed = parseDate(value);
    if (!parsed) return "";
    const [, year, month, day] = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value);
    return new Date(Number(year), Number(month) - 1, Number(day)).toLocaleDateString();
  }

  function filterRepairs(repairs, { query = "", from = "", through = "" } = {}) {
    const search = String(query).trim().toLocaleLowerCase();
    return repairs.filter((repair) => {
      if (from && repair.date_sent < from) return false;
      if (through && repair.date_sent > through) return false;
      if (!search) return true;
      return [
        repair.repair_number,
        repair.device_category,
        repair.manufacturer,
        repair.model_part_number,
        repair.serial_number,
        repair.machine_production_line,
        repair.repair_company,
        repair.failure_description,
        repair.status,
        repair.notes,
      ].some((value) => String(value ?? "").toLocaleLowerCase().includes(search));
    });
  }

  function summarizeRepairs(repairs) {
    const annual = new Map();
    let outstanding = 0;
    let completed = 0;
    let repairCosts = 0;
    let turnaroundTotal = 0;
    let returnedCount = 0;
    const categories = new Map();
    const manufacturers = new Map();

    for (const repair of repairs) {
      const category = String(repair.device_category ?? "").trim() || "Unspecified";
      const manufacturer = String(repair.manufacturer ?? "").trim() || "Unspecified";
      categories.set(category, (categories.get(category) || 0) + 1);
      manufacturers.set(manufacturer, (manufacturers.get(manufacturer) || 0) + 1);
      const year = String(repair.date_sent || "").slice(0, 4);
      if (/^\d{4}$/.test(year)) {
        const row = annual.get(year) || { year, total: 0, vfd: 0 };
        row.total += 1;
        if (String(repair.device_category ?? "").trim().toLowerCase() === "vfd") row.vfd += 1;
        annual.set(year, row);
      }
      if (OUTSTANDING.has(repair.status)) outstanding += 1;
      if (COMPLETED.has(repair.status)) completed += 1;
      repairCosts += Number(repair.repair_cost || 0);
      if (RETURNED.has(repair.status) && repair.date_received) {
        const days = turnaroundDays(repair.date_sent, repair.date_received);
        if (days !== null) {
          turnaroundTotal += days;
          returnedCount += 1;
        }
      }
    }

    return {
      total: repairs.length,
      outstanding,
      completed,
      repairCosts,
      averageTurnaroundDays: returnedCount ? turnaroundTotal / returnedCount : null,
      annual: [...annual.values()].sort((a, b) => b.year.localeCompare(a.year)),
      categories: [...categories.entries()]
        .map(([name, count]) => ({ name, count }))
        .sort((a, b) => a.name.localeCompare(b.name)),
      manufacturers: [...manufacturers.entries()]
        .map(([name, count]) => ({ name, count }))
        .sort((a, b) => a.name.localeCompare(b.name)),
    };
  }

  function allowedStatuses(previousStatus) {
    if (!previousStatus) return ["sent"];
    if (previousStatus === "sent") return STATUSES;
    if (previousStatus === "in_repair")
      return ["in_repair", "received", "returned_unrepaired", "beyond_repair", "cancelled"];
    return [previousStatus];
  }

  function validateRepairDraft(draft, previousStatus = null) {
    if (!String(draft.device_category ?? "").trim()) throw Error("Device category is required.");
    if (!String(draft.manufacturer ?? "").trim()) throw Error("Manufacturer is required.");
    if (!String(draft.model_part_number ?? "").trim()) throw Error("Part / model number is required.");
    if (!parseDate(draft.date_sent)) throw Error("Enter a valid date sent.");
    if (draft.date_received && !parseDate(draft.date_received))
      throw Error("Enter a valid date received.");
    if (draft.date_received && draft.date_received < draft.date_sent)
      throw Error("Date received cannot be earlier than date sent.");
    if (!STATUSES.includes(draft.status)) throw Error("Choose a valid repair status.");
    if (!allowedStatuses(previousStatus).includes(draft.status))
      throw Error("This repair status transition is not allowed.");
    if (RETURNED.has(draft.status) && !draft.date_received)
      throw Error("A received date is required for this status.");
    if (OUTSTANDING.has(draft.status) && draft.date_received)
      throw Error("Clear the received date while the repair is outstanding.");
    if (
      draft.repair_cost !== "" &&
      draft.repair_cost !== null &&
      (!Number.isFinite(Number(draft.repair_cost)) || Number(draft.repair_cost) < 0)
    )
      throw Error("Repair cost must be a nonnegative amount.");
    return true;
  }

  const normalizePart = (value) => String(value ?? "").trim().toLocaleLowerCase();

  function findDuplicateProduct(products, part) {
    const key = normalizePart(part);
    if (!key) return null;
    return (products || []).find((product) => normalizePart(product.part) === key) || null;
  }

  function searchProducts(products, query, limit = 20) {
    const tokens = String(query ?? "")
      .trim()
      .toLocaleLowerCase()
      .split(/\s+/)
      .filter(Boolean);
    if (!tokens.length) return [];
    const first = tokens[0];
    return (products || [])
      .filter((product) => {
        const haystack = [
          product.part,
          product.description,
          product.manufacturer,
          product.supplier,
          product.category,
          product.subcategory,
        ]
          .join(" ")
          .toLocaleLowerCase();
        return tokens.every((token) => haystack.includes(token));
      })
      .sort((a, b) => {
        const aStarts = normalizePart(a.part).startsWith(first) ? 0 : 1;
        const bStarts = normalizePart(b.part).startsWith(first) ? 0 : 1;
        return aStarts - bStarts || String(a.part).localeCompare(String(b.part));
      })
      .slice(0, limit);
  }

  function validateNewProduct(draft) {
    const part = String(draft.part ?? "").trim();
    const category = String(draft.category ?? "").trim();
    const description = String(draft.description ?? "").trim();
    if (!part) throw Error("Part / model number is required.");
    if (part.length > 160) throw Error("Part number is limited to 160 characters.");
    if (!category) throw Error("Product category is required.");
    if (category.length > 120) throw Error("Category is limited to 120 characters.");
    if (String(draft.subcategory ?? "").trim().length > 120)
      throw Error("Subcategory is limited to 120 characters.");
    if (String(draft.manufacturer ?? "").trim().length > 160)
      throw Error("Manufacturer is limited to 160 characters.");
    if (!description) throw Error("Product description is required.");
    if (description.length > 500) throw Error("Description is limited to 500 characters.");
    return true;
  }

  // Values copied from a product into the repair form; blank product fields never overwrite typed values.
  function repairFieldsFromProduct(product, current = {}) {
    return {
      device_category: String(current.device_category ?? "").trim() || product.category || "",
      manufacturer: product.manufacturer || String(current.manufacturer ?? "").trim(),
      model_part_number: product.part || "",
    };
  }

  return {
    STATUSES,
    STATUS_LABELS,
    allowedStatuses,
    filterRepairs,
    findDuplicateProduct,
    formatDate,
    normalizePart,
    repairFieldsFromProduct,
    searchProducts,
    summarizeRepairs,
    turnaroundDays,
    validateNewProduct,
    validateRepairDraft,
  };
});

(() => {
  if (typeof document === "undefined" || !document.getElementById("repairForm")) return;

  const logic = window.RepairTrackingLogic;
  const REPAIR_COLUMNS =
    "id,repair_number,device_category,manufacturer,model_part_number,serial_number,machine_production_line,date_sent,date_received,repair_company,failure_description,repair_cost,notes,status,product_id,product_description,product_category,product_subcategory,created_by,updated_by,created_at,updated_at";
  const PAGE_SIZE = 1000;
  let repairs = [];
  let currentRepair = null;
  let selectedProduct = null;
  let repairProductPicker = null;
  let loading = false;
  let loadedOnce = false;

  const canEdit = () =>
    ["owner", "admin", "manager", "supervisor", "user", "employee"].includes(profile?.role);

  function renderSelectedProduct() {
    const box = $("repairProductSelected");
    if (selectedProduct) {
      repairProductPicker?.setSelected(selectedProduct);
    } else if (currentRepair?.product_id || currentRepair?.product_description) {
      const snapshot = [currentRepair.product_category, currentRepair.product_subcategory]
        .filter(Boolean)
        .join(" · ");
      box.innerHTML = `<div class="muted">Product snapshot at registration:</div><div class="product-selection-detail-grid"><span><b>Description:</b> ${esc(currentRepair.product_description || "")}</span>${snapshot ? `<span><b>Category:</b> ${esc(currentRepair.product_category || "")}</span><span><b>Subcategory:</b> ${esc(currentRepair.product_subcategory || "")}</span>` : ""}</div>`;
      box.classList.remove("hidden");
    } else {
      repairProductPicker?.clear();
    }
  }

  function hideProductResults() {
    $("repairProductResults").classList.add("hidden");
    $("repairProductSearch").setAttribute("aria-expanded", "false");
  }

  function selectProduct(product) {
    selectedProduct = product;
    const fields = logic.repairFieldsFromProduct(product, repairDraft());
    $("repairCategory").value = fields.device_category;
    $("repairManufacturer").value = fields.manufacturer;
    $("repairModel").value = fields.model_part_number;
  }

  function openProductPanel() {
    const typed = $("repairProductSearch").value.trim();
    $("newProductPart").value = typed;
    for (const id of ["newProductCategory", "newProductSubcategory", "newProductManufacturer", "newProductDescription"])
      $(id).value = "";
    $("newProductHelp").textContent = "";
    renderProductCategoryOptions();
    $("repairProductPanel").classList.remove("hidden");
    hideProductResults();
    $("newProductPart").focus();
  }

  function closeProductPanel() {
    $("repairProductPanel").classList.add("hidden");
  }

  function renderProductCategoryOptions() {
    const source = typeof products === "undefined" ? [] : products;
    const categories = ProductSelection.categories(source);
    $("newProductCategoryList").innerHTML = categories
      .map((value) => `<option value="${esc(value)}"></option>`)
      .join("");
  }

  async function saveNewProduct() {
    if (!canEdit()) throw Error("Your role cannot add products from Repair Tracking.");
    const draft = {
      part: $("newProductPart").value.trim(),
      category: $("newProductCategory").value.trim(),
      subcategory: $("newProductSubcategory").value.trim(),
      manufacturer: $("newProductManufacturer").value.trim(),
      description: $("newProductDescription").value.trim(),
    };
    logic.validateNewProduct(draft);
    const duplicate = logic.findDuplicateProduct(products, draft.part);
    if (duplicate) {
      closeProductPanel();
      selectProduct(duplicate);
      notify("That part number already exists. The existing product was selected.");
      return;
    }
    const created = checked(
      await db
        .rpc("create_product_for_repair", {
          p_part: draft.part,
          p_category: draft.category,
          p_subcategory: draft.subcategory,
          p_manufacturer: draft.manufacturer,
          p_description: draft.description,
        })
        .single(),
    );
    await refresh();
    closeProductPanel();
    selectProduct(products.find((p) => p.id === created.id) || created);
    notify("Product created and selected. No inventory was changed.");
  }

  function repairDraft() {
    return {
      device_category: $("repairCategory").value.trim(),
      manufacturer: $("repairManufacturer").value.trim(),
      model_part_number: $("repairModel").value.trim(),
      serial_number: $("repairSerial").value.trim() || null,
      machine_production_line: $("repairMachine").value.trim() || null,
      repair_company: $("repairCompany").value.trim() || null,
      date_sent: $("repairDateSent").value,
      date_received: $("repairDateReceived").value || null,
      repair_cost: $("repairCost").value.trim(),
      failure_description: $("repairFailure").value.trim() || null,
      status: $("repairStatus").value,
      notes: $("repairNotes").value.trim() || null,
    };
  }

  function renderAnnual(annual) {
    $("repairAnnualRows").innerHTML =
      annual
        .map(
          (row) =>
            `<tr><td>${esc(row.year)}</td><td>${esc(row.total)}</td><td>${esc(row.vfd)}</td></tr>`,
        )
        .join("") || '<tr><td colspan="3" class="muted">No repair records yet.</td></tr>';
  }

  function renderBreakdown(target, rows, label) {
    $(target).innerHTML =
      rows
        .map((row) => `<tr><td>${esc(row.name)}</td><td>${esc(row.count)}</td></tr>`)
        .join("") || `<tr><td colspan="2" class="muted">No ${label} yet.</td></tr>`;
  }

  function renderRepairs() {
    const rangeRepairs = logic.filterRepairs(repairs, {
      from: $("repairFrom").value,
      through: $("repairThrough").value,
    });
    const stats = logic.summarizeRepairs(rangeRepairs);
    $("repairTotal").textContent = String(stats.total);
    $("repairOutstanding").textContent = String(stats.outstanding);
    $("repairCompleted").textContent = String(stats.completed);
    $("repairCosts").textContent = money(stats.repairCosts);
    $("repairTurnaround").textContent =
      stats.averageTurnaroundDays === null ? "—" : `${stats.averageTurnaroundDays.toFixed(1)} days`;
    renderAnnual(logic.summarizeRepairs(repairs).annual);
    renderBreakdown("repairCategoryRows", stats.categories, "device categories");
    renderBreakdown("repairManufacturerRows", stats.manufacturers, "manufacturers");

    const visible = logic.filterRepairs(repairs, {
      query: $("repairSearch").value,
      from: $("repairFrom").value,
      through: $("repairThrough").value,
    });
    $("repairShownCount").textContent = `Showing ${visible.length} of ${repairs.length} repair records`;
    $("repairRows").innerHTML =
      visible
        .map((repair) => {
          const turnaround =
            repair.date_received &&
            ["received", "returned_unrepaired"].includes(repair.status)
              ? logic.turnaroundDays(repair.date_sent, repair.date_received)
              : null;
          const actions = canEdit()
            ? `<button type="button" data-repair-edit="${esc(repair.id)}">Edit</button>`
            : "";
          return `<tr><td>${esc(repair.repair_number)}</td><td>${esc(logic.formatDate(repair.date_sent))}</td><td>${esc(repair.device_category)}</td><td>${esc(repair.manufacturer)} / ${esc(repair.model_part_number)}</td><td>${esc(repair.serial_number || "—")}</td><td><span class="repair-status">${esc(logic.STATUS_LABELS[repair.status] || repair.status)}</span></td><td>${esc(logic.formatDate(repair.date_received) || "—")}</td><td>${repair.repair_cost === null ? "—" : esc(money(repair.repair_cost))}</td><td>${turnaround === null ? "—" : `${turnaround} days`}</td><td>${actions}</td></tr>`;
        })
        .join("") ||
      '<tr><td colspan="10" class="muted">No repair records match these filters.</td></tr>';
  }

  function setFormMode(repair = null) {
    currentRepair = repair;
    selectedProduct = null;
    $("repairForm").reset();
    closeProductPanel();
    repairProductPicker?.clear();
    const controls = [
      "repairProductSearch",
      "repairCategory",
      "repairManufacturer",
      "repairModel",
      "repairSerial",
      "repairMachine",
      "repairCompany",
      "repairDateSent",
      "repairDateReceived",
      "repairCost",
      "repairFailure",
      "repairStatus",
      "repairNotes",
    ];
    for (const id of controls) $(id).disabled = !canEdit();

    if (repair) {
      $("repairCategory").value = repair.device_category;
      $("repairManufacturer").value = repair.manufacturer;
      $("repairModel").value = repair.model_part_number;
      $("repairSerial").value = repair.serial_number || "";
      $("repairMachine").value = repair.machine_production_line || "";
      $("repairCompany").value = repair.repair_company || "";
      $("repairDateSent").value = repair.date_sent;
      $("repairDateSent").disabled = true;
      $("repairDateReceived").value = repair.date_received || "";
      $("repairCost").value = repair.repair_cost ?? "";
      $("repairFailure").value = repair.failure_description || "";
      $("repairNotes").value = repair.notes || "";
      const allowed = logic.allowedStatuses(repair.status);
      $("repairStatus").innerHTML = allowed
        .map(
          (status) =>
            `<option value="${esc(status)}">${esc(logic.STATUS_LABELS[status])}</option>`,
        )
        .join("");
      $("repairStatus").value = repair.status;
      $("saveRepair").textContent = "Save repair changes";
      $("repairFormHelp").textContent = `Editing ${repair.repair_number}. Date sent and repair identity cannot be changed.`;
      $("cancelRepairEdit").classList.remove("hidden");
    } else {
      $("repairDateSent").disabled = !canEdit();
      $("repairStatus").innerHTML = '<option value="sent">Sent</option>';
      $("repairStatus").value = "sent";
      $("saveRepair").textContent = "Register repair";
      $("repairFormHelp").textContent = canEdit()
        ? "New repairs start with status Sent."
        : "Your account has read-only repair access.";
      $("cancelRepairEdit").classList.add("hidden");
    }
    $("saveRepair").disabled = !canEdit();
    $("repairProductSearch").disabled = !canEdit() || !!repair;
    renderSelectedProduct();
  }

  async function loadRepairs(force = false) {
    if (loading || (loadedOnce && !force)) return;
    loading = true;
    $("repairShownCount").textContent = "Loading repair records…";
    try {
      const loaded = [];
      for (let offset = 0; ; offset += PAGE_SIZE) {
        const result = await db
          .from("device_repairs")
          .select(REPAIR_COLUMNS)
          .order("date_sent", { ascending: false })
          .order("repair_number", { ascending: false })
          .range(offset, offset + PAGE_SIZE - 1);
        const batch = checked(result) || [];
        loaded.push(...batch);
        if (batch.length < PAGE_SIZE) break;
      }
      repairs = loaded;
      loadedOnce = true;
      renderRepairs();
    } catch (error) {
      $("repairShownCount").textContent = "Repair records could not be loaded.";
      throw error;
    } finally {
      loading = false;
    }
  }

  $("repairForm").addEventListener("submit", (event) => {
    event.preventDefault();
    safe(async () => {
      if (!canEdit()) throw Error("Your role has read-only repair access.");
      const draft = repairDraft();
      logic.validateRepairDraft(draft, currentRepair?.status || null);
      const editing = !!currentRepair;
      const payload = {
        device_category: draft.device_category,
        manufacturer: draft.manufacturer,
        model_part_number: draft.model_part_number,
        serial_number: draft.serial_number,
        machine_production_line: draft.machine_production_line,
        repair_company: draft.repair_company,
        date_received: draft.date_received,
        repair_cost: draft.repair_cost === "" ? null : Number(draft.repair_cost),
        failure_description: draft.failure_description,
        status: draft.status,
        notes: draft.notes,
      };
      if (currentRepair) {
        checked(
          await db
            .from("device_repairs")
            .update(payload)
            .eq("id", currentRepair.id)
            .select("id")
            .single(),
        );
      } else {
        checked(
          await db
            .from("device_repairs")
            .insert({
              ...payload,
              date_sent: draft.date_sent,
              product_id: selectedProduct?.id || null,
            })
            .select("id")
            .single(),
        );
      }
      setFormMode();
      await loadRepairs(true);
      notify(editing ? "Repair record updated." : "Repair registered.");
    });
  });

  $("repairRows").addEventListener("click", (event) => {
    const button = event.target.closest("button[data-repair-edit]");
    if (!button) return;
    const repair = repairs.find((row) => row.id === button.dataset.repairEdit);
    if (repair) {
      setFormMode(repair);
      $("repairForm").scrollIntoView({ behavior: "smooth", block: "start" });
    }
  });
  $("cancelRepairEdit").addEventListener("click", () => setFormMode());
  repairProductPicker = ProductSelection.createPicker({
    inputId: "repairProductSearch",
    resultsId: "repairProductResults",
    detailsId: "repairProductSelected",
    getProducts: () => (typeof products === "undefined" ? [] : products),
    canCreate: canEdit,
    createLabel: "+ Add New Product",
    onCreate: openProductPanel,
    onSelect: (product) => {
      selectedProduct = product;
      if (product) selectProduct(product);
    },
  });
  $("newProductCancel").addEventListener("click", closeProductPanel);
  $("newProductSave").addEventListener("click", () => {
    $("newProductSave").disabled = true;
    safe(saveNewProduct).finally(() => {
      $("newProductSave").disabled = false;
    });
  });
  $("repairProductPanel").addEventListener("keydown", (event) => {
    if (event.key === "Enter" && event.target.tagName === "INPUT") {
      event.preventDefault();
      $("newProductSave").click();
    }
    if (event.key === "Escape") closeProductPanel();
  });
  $("repairSearch").addEventListener("input", renderRepairs);
  $("repairFrom").addEventListener("change", renderRepairs);
  $("repairThrough").addEventListener("change", renderRepairs);
  $("refreshRepairs").addEventListener("click", () => safe(() => loadRepairs(true)));
  $("clearRepairFilters").addEventListener("click", () => {
    $("repairSearch").value = "";
    $("repairFrom").value = "";
    $("repairThrough").value = "";
    renderRepairs();
  });
  document.querySelector('[data-tab="repairs"]').addEventListener("click", () => {
    setFormMode(currentRepair);
    safe(() => loadRepairs());
  });

  setFormMode();
})();
