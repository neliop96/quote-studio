      let conditionTransactionPending = false;
      let legacyTransactionPending = false;
      function inventoryStatus(qty, level) {
        if (Number(qty) <= 0) return "out";
        if (Number(qty) <= Number(level)) return "reorder";
        return "ok";
      }
      function conditionCostKnown(row) {
        return row.cost_status === "verified" && row.avg_cost !== null &&
          row.avg_cost !== undefined && Number.isFinite(Number(row.avg_cost));
      }
      function isConditionValidationError(error) {
        const messages = {
          "22023": [
            "Insufficient condition stock",
            "Invalid condition inventory transaction",
            "Verified receipt cost required",
            "Product must be classified as bulk before stock movement",
            "Bulk stock movement forbidden for product with serialized units",
          ],
          "23503": ["Product not found or inactive"],
          "42501": ["Login required", "Inventory change permission required", "Deferred inventory workflow is disabled"],
          "P0001": ["Issue quantity must be positive"],
        };
        return typeof error?.code === "string" && typeof error.message === "string" &&
          (messages[error.code] || []).includes(error.message);
      }
      function invalidateConditionInventory(reason) {
        conditionBalances = null;
        conditionMovements = null;
        productTracking = null;
        conditionInventoryError = reason;
      }
      function renderConditionInventory() {
        $("conditionInventoryPanel").classList.toggle("hidden", !inventory2Enabled);
        $("conditionMovementPanel").classList.toggle("hidden", !inventory2Enabled);
        if (!inventory2Enabled) return;
        const available = conditionBalances !== null && conditionMovements !== null && productTracking !== null;
        $("conditionInventoryError").textContent = available
          ? ""
          : `Condition inventory unavailable: ${conditionInventoryError || "not loaded"}. Refresh before recording a transaction.`;
        for (const id of ["conditionProduct", "conditionType", "stockCondition", "conditionQty", "conditionCost", "conditionRef", "conditionNote", "recordConditionStock"]) {
          $(id).disabled = !available || !canManuallyChangeInventory() || conditionTransactionPending;
        }
        $("conditionTrackingMode").disabled = !available || !isAdminRole() || conditionTransactionPending;
        $("saveConditionTracking").disabled = !available || !isAdminRole() || conditionTransactionPending;
        const tracking = productTracking?.find((row) => row.product_id === $("conditionProduct").value);
        $("conditionTrackingStatus").textContent = !available ? "Tracking classification unavailable." :
          !$("conditionProduct").value ? "Select a product to view its tracking classification." :
          `Selected product: ${tracking?.tracking_mode || "unclassified"}.`;
        $("recordConditionStock").title = !canManuallyChangeInventory()
          ? "Owner, Admin, or Manager permission required"
          : available ? "" : "Condition inventory must load before recording a transaction";
        if (!available) {
          $("conditionStockRows").innerHTML = '<tr><td colspan="6" class="muted">Condition balances unavailable.</td></tr>';
          $("conditionStockTotals").textContent = "";
          $("conditionMovementRows").innerHTML = '<tr><td colspan="9" class="muted">Condition history unavailable.</td></tr>';
          return;
        }
        const labels = { new: "New", refurbished: "Refurbished", inspection_hold: "Inspection hold" };
        const balances = conditionBalances.filter((row) => row.condition !== "legacy_unclassified");
        $("conditionStockRows").innerHTML = balances.map((row) => {
          const known = conditionCostKnown(row);
          const value = Number(row.qty) === 0 ? money(0) : known ? money(Number(row.qty) * Number(row.avg_cost)) : "Unavailable";
          const part = row.products?.part || "Unknown product";
          const inactive = row.products?.active === false ? " (inactive)" : "";
          return `<tr><td>${esc(part + inactive)}</td><td>${esc(labels[row.condition] || row.condition)}</td><td>${esc(row.qty)}</td><td>${known ? money(row.avg_cost) : "Unavailable"}</td><td>${esc(row.cost_status)}</td><td>${value}</td></tr>`;
        }).join("") || '<tr><td colspan="6" class="muted">No condition balances.</td></tr>';
        $("conditionStockTotals").textContent = Object.entries(labels).map(([condition, label]) => {
          const rows = balances.filter((row) => row.condition === condition);
          const qty = rows.reduce((sum, row) => sum + Number(row.qty), 0);
          const unknown = rows.some((row) => Number(row.qty) > 0 && !conditionCostKnown(row));
          const value = unknown ? "Unavailable (unknown or mixed cost)" :
            money(rows.reduce((sum, row) => sum + Number(row.qty) * (conditionCostKnown(row) ? Number(row.avg_cost) : 0), 0));
          return `${label}: ${qty} units, value ${value}`;
        }).join(" | ");
        $("conditionMovementRows").innerHTML = conditionMovements.map((m) =>
          `<tr><td>${esc(new Date(m.created_at).toLocaleString())}</td><td>${esc(m.products?.part || "Unknown product")}</td><td>${esc(labels[m.condition] || m.condition)}</td><td>${esc(m.movement_type)}</td><td>${m.delta > 0 ? "+" : ""}${esc(m.delta)}</td><td>${esc(m.qty_after)}</td><td>${esc(m.cost_status)}</td><td>${esc(m.reference)}</td><td>${esc(movementActors[String(m.actor)] || (String(m.actor) === String(user?.id) ? profile?.full_name || user?.email : null) || "Unknown")}</td></tr>`
        ).join("") || '<tr><td colspan="9" class="muted">No condition movements.</td></tr>';
      }
      function renderInventory() {
        const canChange = canManuallyChangeInventory();
        const stockVerified = !inventory2Enabled ||
          (conditionBalances !== null && conditionMovements !== null && productTracking !== null);
        $("legacyInventoryHeading").textContent = inventory2Enabled ? "Legacy inventory overview" : "Inventory overview";
        $("legacyInventoryHelp").classList.toggle("hidden", !inventory2Enabled);
        $("legacyMovementHeading").textContent = inventory2Enabled ? "Record legacy movement" : "Record movement";
        $("legacyHistoryHeading").textContent = inventory2Enabled ? "Recent legacy inventory movements" : "Recent inventory movements";
        for (const id of ["stockProduct", "stockType", "stockQty", "stockCost", "stockRef", "stockNote", "recordStock"]) {
          $(id).disabled = !canChange || !stockVerified || legacyTransactionPending;
        }
        $("recordStock").title = !canChange ? "Owner, Admin, or Manager permission required" :
          stockVerified ? "" : "Inventory data must be reloaded before recording a transaction";
        const map = new Map(inventory.map((r) => [r.product_id, r]));
        const legacyBalances = new Map((conditionBalances || [])
          .filter((r) => r.condition === "legacy_unclassified")
          .map((r) => [r.product_id, r]));
        const legacyQuantityKnown = (id) => !inventory2Enabled ||
          (conditionBalances !== null &&
            Number(map.get(id)?.qty ?? 0) === Number(legacyBalances.get(id)?.qty ?? 0));
        const mismatch = inventory2Enabled && conditionBalances !== null &&
          [...new Set([...map.keys(), ...legacyBalances.keys()])].some((id) => !legacyQuantityKnown(id));
        const legacyAvailable = !inventory2Enabled || (conditionBalances !== null && !mismatch);
        $("legacyInventoryWarning").classList.toggle("hidden", legacyAvailable);
        $("legacyInventoryWarning").textContent = conditionBalances === null
          ? "Legacy quantities and values cannot be reconciled while condition inventory is unavailable."
          : "Legacy quantities do not match condition balances. Totals and affected products are unavailable; refresh and investigate before relying on them.";
        const entries = products.map((p) => {
          const r = map.get(p.id) || { qty: 0, avg_cost: 0, reorder_level: 0 };
          return { p, r, status: legacyQuantityKnown(p.id) ? inventoryStatus(r.qty, r.reorder_level) : "unknown" };
        });
        $("stockUnits").textContent = legacyAvailable
          ? inventory.reduce((s, r) => s + Number(r.qty || 0), 0)
          : "Unavailable";
        const legacyCostKnown = (r) => {
          if (!inventory2Enabled) return true;
          if (!legacyQuantityKnown(r.product_id)) return false;
          if (Number(r.qty) === 0) return true;
          const balance = legacyBalances.get(r.product_id);
          return !!balance && conditionCostKnown(balance) && Number(balance.qty) === Number(r.qty) &&
            Number(balance.avg_cost) === Number(r.avg_cost);
        };
        $("stockValue").textContent = !legacyAvailable || inventory.some((r) => !legacyCostKnown(r))
          ? "Unavailable"
          : money(inventory.reduce((s, r) => s + Number(r.qty || 0) * Number(r.avg_cost || 0), 0));
        $("stockLow").textContent = !legacyAvailable ? "Unavailable" : entries.filter(
          (e) => e.status === "out" || e.status === "reorder",
        ).length;
        const filter = $("inventoryStatusFilter").value;
        const inventoryQuery = $("inventorySearch").value.trim().toLocaleLowerCase();
        const matchingProductIds = new Set(
          ProductSelection.searchProducts(products, inventoryQuery).map((product) => product.id),
        );
        const visible = entries.filter(
          ({ p, status }) =>
            (filter === "all" || status === filter) &&
            matchingProductIds.has(p.id),
        );
        $("inventoryShownCount").textContent =
          `Showing ${visible.length} of ${entries.length} products`;
        const labels = { ok: "OK", reorder: "Reorder", out: "Out of Stock", unknown: "Unavailable" };
        $("stockRows").innerHTML =
          visible
            .map(
              ({ p, r, status }) =>
                `<tr><td>${esc(p.part)}</td><td>${legacyQuantityKnown(p.id) ? esc(r.qty) : "Unavailable"}</td><td>${legacyCostKnown({ ...r, product_id: p.id }) ? money(r.avg_cost) : "Unavailable"}</td><td>${legacyCostKnown({ ...r, product_id: p.id }) ? money(r.qty * r.avg_cost) : "Unavailable"}</td><td>${esc(r.reorder_level)}</td><td><span class="stock-status stock-${status}">${labels[status]}</span></td><td>${isAdminRole(profile.role) ? `<button data-reorder="${esc(p.id)}">Set reorder</button>` : ""}</td></tr>`,
            )
            .join("") ||
          '<tr><td colspan="7" class="muted">No products match this filter.</td></tr>';
        const pmap = new Map(products.map((p) => [p.id, p.part]));
        const mf = $("movementArchiveFilter").value;
        const movementQuery = $("movementSearch").value.trim().toLocaleLowerCase();
        const shown = movements.filter((m) => {
          if (mf !== "all" && !(mf === "archived" ? !!m.archived_at : !m.archived_at)) return false;
          const actorName =
            movementActors[String(m.actor)] ||
            (String(m.actor) === String(user?.id) ? profile?.full_name || user?.email : null) ||
            "";
          return [
            pmap.get(m.product_id),
            m.movement_type,
            m.reference,
            actorName,
            m.notes,
            m.delta,
            m.qty_after,
          ].some((v) =>
            String(v ?? "")
              .toLocaleLowerCase()
              .includes(movementQuery),
          );
        });
        $("movementRows").innerHTML =
          shown
            .map(
              (m) =>
                `<tr><td>${esc(new Date(m.created_at).toLocaleString())}</td><td>${esc(pmap.get(m.product_id) || "Unknown product")}</td><td>${esc(m.movement_type)}</td><td>${m.delta > 0 ? "+" : ""}${esc(m.delta)}</td><td>${esc(m.qty_after)}</td><td>${esc(m.reference)}</td><td>${esc(movementActors[String(m.actor)] || (String(m.actor) === String(user?.id) ? profile?.full_name || user?.email : null) || "Unknown")}</td><td>${m.archived_at ? "Archived" : "Active"}</td><td>${isAdminRole(profile.role) ? `<button data-movement-id="${esc(m.id)}" data-movement-action="${m.archived_at ? "restore" : "archive"}">${m.archived_at ? "Restore" : "Archive"}</button>` : ""}</td></tr>`,
            )
            .join("") ||
          '<tr><td colspan="9" class="muted">No movements match this filter.</td></tr>';
        renderConditionInventory();
      }
      $("movementArchiveFilter").onchange = renderInventory;
      $("movementRows").onclick = (e) =>
        safe(async () => {
          const b = e.target.closest("button[data-movement-id]");
          if (!b) return;
          if (!isAdminRole()) throw Error("Admin required");
          const id = b.dataset.movementId,
            action = b.dataset.movementAction;
          if (
            !confirm(
              `${action === "archive" ? "Archive" : "Restore"} this inventory movement? This will not change stock quantities.`,
            )
          )
            return;
          checked(
            await db.rpc("set_stock_movement_archived", {
              p_movement: id,
              p_archived: action === "archive",
            }),
          );
          await refresh();
          notify(`Movement ${action === "archive" ? "archived" : "restored"}`);
        });
      $("inventorySearch").oninput = renderInventory;
      $("movementSearch").oninput = renderInventory;
      $("inventoryStatusFilter").onchange = renderInventory;
      $("conditionProduct").onchange = () => {
        $("conditionTrackingMode").value = "";
        renderConditionInventory();
      };
      $("saveConditionTracking").onclick = () =>
        safe(async () => {
          if (!inventory2Enabled || productTracking === null) throw Error("Tracking classification unavailable");
          if (conditionTransactionPending) throw Error("A condition transaction is already in progress");
          if (!isAdminRole()) throw Error("Owner or admin permission required");
          const product = $("conditionProduct").value;
          const mode = $("conditionTrackingMode").value;
          if (!products.some((p) => p.id === product) || !["bulk", "serialized"].includes(mode))
            throw Error("Select an active product and tracking mode");
          if (!confirm(`Classify this product as ${mode}? Verify its actual tracking requirements first.`)) return;
          conditionTransactionPending = true;
          renderConditionInventory();
          try {
            try {
              checked(await db.rpc("set_inventory_product_tracking", { p_product: product, p_mode: mode }));
            } catch (error) {
              productTracking = null;
              conditionBalances = null;
              conditionMovements = null;
              conditionInventoryError = "Tracking classification could not be confirmed";
              throw Error(`Classification not confirmed: ${error.message || String(error)}. Refresh and verify before retrying.`);
            }
            try {
              await refresh();
            } catch (error) {
              productTracking = null;
              conditionBalances = null;
              conditionMovements = null;
              conditionInventoryError = error.message || String(error);
              throw Error(`Classification saved, but refresh failed: ${error.message || String(error)}. Refresh before retrying.`);
            }
            if (conditionInventoryError) throw Error(`Classification saved, but inventory reload failed: ${conditionInventoryError}`);
            notify("Product tracking classification saved");
          } finally {
            conditionTransactionPending = false;
            renderInventory();
          }
        });
      $("stockRows").onclick = (e) =>
        safe(async () => {
          const id = e.target.dataset.reorder;
          if (!id) return;
          const value = prompt("New minimum reorder quantity (whole number):");
          if (value === null) return;
          const n = Number(value);
          if (!Number.isSafeInteger(n) || n < 0) throw Error("Invalid reorder level");
          checked(await db.rpc("set_reorder_level", { p_product: id, p_level: n }));
          await refresh();
        });
      $("recordStock").onclick = () =>
        safe(async () => {
          if (!canManuallyChangeInventory()) throw Error("Owner, Admin, or Manager permission required");
          if (inventory2Enabled && (conditionBalances === null || conditionMovements === null || productTracking === null))
            throw Error("Inventory data is unverified; reload before recording a transaction");
          if (legacyTransactionPending) throw Error("A legacy transaction is already in progress");
          const type = $("stockType").value,
            qty = Number($("stockQty").value),
            cost = $("stockCost").value.trim() === "" ? null : Number($("stockCost").value);
          if (!Number.isSafeInteger(qty) || qty < 0 || (type !== "adjust" && qty === 0))
            throw Error("Enter a valid whole-number quantity");
          if (type === "receive" && (cost === null || !Number.isFinite(cost) || cost < 0))
            throw Error("Receipt cost per unit required");
          legacyTransactionPending = true;
          renderInventory();
          try {
            try {
              checked(await db.rpc("record_stock_movement", {
              p_product: $("stockProduct").value,
              p_type: type,
              p_quantity: qty,
              p_cost: cost,
              p_reference: $("stockRef").value,
              p_notes: $("stockNote").value,
              }));
            } catch (error) {
              if (inventory2Enabled) {
                conditionBalances = null;
                conditionMovements = null;
                conditionInventoryError = "Legacy transaction result could not be confirmed";
              }
              throw Error(`Legacy transaction not confirmed: ${error.message || String(error)}. Check stock and history before retrying.`);
            }
            try {
              await refresh();
            } catch (error) {
              conditionBalances = null;
              conditionMovements = null;
              conditionInventoryError = error.message || String(error);
              throw Error(`Legacy transaction saved, but refresh failed: ${error.message || String(error)}. Do not retry the transaction.`);
            }
            notify("Stock movement saved for everyone");
          } finally {
            legacyTransactionPending = false;
            renderInventory();
          }
        });
      $("recordConditionStock").onclick = () =>
        safe(async () => {
          if (!inventory2Enabled || conditionBalances === null || conditionMovements === null || productTracking === null)
            throw Error("Condition inventory is unavailable");
          if (conditionTransactionPending) throw Error("A condition transaction is already in progress");
          if (!canManuallyChangeInventory()) throw Error("Owner, Admin, or Manager permission required");
          const product = $("conditionProduct").value;
          const condition = $("stockCondition").value;
          const type = $("conditionType").value;
          const qty = Number($("conditionQty").value);
          const cost = $("conditionCost").value.trim() === "" ? null : Number($("conditionCost").value);
          if (!products.some((p) => p.id === product)) throw Error("Select an active product");
          if (!productTracking.some((row) => row.product_id === product && row.tracking_mode === "bulk"))
            throw Error("An owner or admin must classify this product as bulk before stock movement");
          if (!["new", "refurbished"].includes(condition) || !["receive", "issue"].includes(type))
            throw Error("Invalid condition transaction");
          if (!Number.isSafeInteger(qty) || qty < 1) throw Error("Enter a positive whole-number quantity");
          if (type === "receive" && (cost === null || !Number.isFinite(cost) || cost < 0))
            throw Error("Verified receipt cost per unit required");
          conditionTransactionPending = true;
          renderConditionInventory();
          try {
            const serialized = checked(await db.from("inventory_units").select("id")
              .eq("product_id", product).not("serial_number", "is", null).limit(1));
            if (!Array.isArray(serialized)) throw Error("Serial tracking status is unavailable");
            if (serialized.length) throw Error("This product has serialized units; bulk condition transactions are not supported");
            const args = {
              p_product: product,
              p_condition: condition,
              p_quantity: qty,
              p_reference: $("conditionRef").value,
              p_notes: $("conditionNote").value,
            };
            let result;
            try {
              if (type === "receive") {
                result = await db.rpc("record_condition_stock_movement", {
                  ...args, p_type: "receive", p_cost: cost, p_cost_status: "verified",
                });
              } else {
                result = await db.rpc("record_condition_stock_issue", args);
              }
            } catch (error) {
              invalidateConditionInventory("Condition transaction result could not be confirmed; inventory data is unverified");
              throw Error(`Condition transaction not confirmed: ${error.message || String(error)}. Check stock and history before retrying.`);
            }
            if (!result || typeof result !== "object") {
              invalidateConditionInventory("Condition transaction result could not be confirmed; inventory data is unverified");
              throw Error("Condition transaction not confirmed: invalid server response. Check stock and history before retrying.");
            }
            if (result.error) {
              const error = result.error;
              if (!isConditionValidationError(error)) {
                invalidateConditionInventory("Condition transaction result could not be confirmed; inventory data is unverified");
                throw Error(`Condition transaction not confirmed: ${error.message || String(error)}. Check stock and history before retrying.`);
              }
              invalidateConditionInventory("Refreshing inventory after a rejected transaction");
              renderInventory();
              try {
                await refresh();
                if (conditionInventoryError || conditionBalances === null ||
                    conditionMovements === null || productTracking === null)
                  throw Error(conditionInventoryError || "Condition inventory reload incomplete");
              } catch (refreshError) {
                const reason = refreshError.message || String(refreshError);
                invalidateConditionInventory(`Inventory data is unverified: ${reason}. Reload before recording a transaction`);
                throw Error(`${error.message}. Inventory refresh failed: ${reason}. Data is unverified; reload before recording another transaction.`);
              }
              throw Error(`${error.message}. Transaction rejected; inventory has been refreshed.`);
            }
            invalidateConditionInventory("Refreshing inventory after a saved transaction");
            renderInventory();
            try {
              await refresh();
            } catch (error) {
              invalidateConditionInventory(`Inventory data is unverified: ${error.message || String(error)}`);
              throw Error(`Transaction saved, but refresh failed: ${error.message || String(error)}. Do not retry the transaction.`);
            }
            if (conditionInventoryError || conditionBalances === null || conditionMovements === null || productTracking === null) {
              const reason = conditionInventoryError || "Condition inventory reload incomplete";
              invalidateConditionInventory(`Inventory data is unverified: ${reason}`);
              throw Error(`Transaction saved, but condition inventory could not reload: ${reason}. Do not retry the transaction.`);
            }
            notify("Condition stock movement saved for everyone");
          } finally {
            conditionTransactionPending = false;
            renderInventory();
          }
        });
      if (SUPABASE_URL.includes("YOUR_"))
        notify(
          "Setup needed: add your Supabase URL and publishable key in js/core.js, then host over HTTPS.",
          true,
        );
      else safe(loadSession);
    
