      function options(id, arr, placeholder = "Select") {
        const previous = $(id).value;
        $(id).innerHTML =
          '<option value="">' +
          esc(placeholder) +
          "</option>" +
          arr.map((x) => `<option value="${esc(x.value)}">${esc(x.label)}</option>`).join("");
        if (arr.some((x) => String(x.value) === previous)) $(id).value = previous;
      }
      function productSuggestions(id, values) {
        const menu = $(id);
        const input = menu.parentElement.querySelector("input");
        input.suggestionValues = [
          ...new Set(values.filter((value) => typeof value === "string" && value.trim())),
        ].sort((a, b) => a.localeCompare(b));
        if (input.dataset.suggestionsReady) return;
        input.dataset.suggestionsReady = "true";

        const toggle = menu.parentElement.querySelector(".suggestion-toggle");
        const close = () => {
          menu.classList.add("hidden");
          input.setAttribute("aria-expanded", "false");
          toggle.setAttribute("aria-expanded", "false");
        };
        const show = () => {
          const query = input.value.trim().toLocaleLowerCase();
          const matches = input.suggestionValues.filter((value) =>
            value.toLocaleLowerCase().includes(query),
          );
          menu.innerHTML = matches
            .map(
              (value) =>
                `<button type="button" class="suggestion-option" role="option" data-suggestion="${esc(value)}">${esc(value)}</button>`,
            )
            .join("");
          menu.classList.toggle("hidden", matches.length === 0);
          input.setAttribute("aria-expanded", String(matches.length > 0));
          toggle.setAttribute("aria-expanded", String(matches.length > 0));
        };
        input.addEventListener("focus", show);
        input.addEventListener("input", show);
        input.addEventListener("keydown", (event) => {
          if (event.key === "ArrowDown") {
            event.preventDefault();
            if (menu.classList.contains("hidden")) show();
            menu.querySelector(".suggestion-option")?.focus();
          } else if (event.key === "Escape") close();
        });
        toggle.addEventListener("click", () => {
          if (menu.classList.contains("hidden")) {
            input.focus();
            show();
          } else close();
        });
        menu.addEventListener("click", (event) => {
          const option = event.target.closest(".suggestion-option");
          if (!option) return;
          input.value = option.dataset.suggestion;
          input.focus();
          close();
        });
        menu.addEventListener("keydown", (event) => {
          if (event.key === "Escape") {
            close();
            input.focus();
          } else if (event.key === "ArrowDown" || event.key === "ArrowUp") {
            event.preventDefault();
            const options = [...menu.querySelectorAll(".suggestion-option")];
            const index = options.indexOf(document.activeElement);
            const next = event.key === "ArrowDown" ? index + 1 : index - 1;
            if (options[next]) options[next].focus();
            else if (event.key === "ArrowUp") input.focus();
          }
        });
        document.addEventListener("click", (event) => {
          if (!menu.parentElement.contains(event.target)) close();
        });
      }
      function renderAll() {
        renderProducts();
        renderCustomers();
        renderQuotes();
        renderProjects();
        renderInventory();
        $("teamRows").innerHTML = team
          .map(
            (account) => {
              const status = account.approved
                ? "Approved"
                : account.revoked_at
                  ? "Revoked"
                  : "Pending";
              const action =
                account.user_id === user?.id
                  ? ""
                  : `<button type="button" data-account-action="${account.approved ? "revoke" : "approve"}" data-user-id="${esc(account.user_id)}">${account.approved ? "Revoke access" : "Approve access"}</button>`;
              return `<tr><td>${esc(account.full_name || "Unnamed employee")}</td><td>${esc(account.email || "Not available")}</td><td>${esc(account.role)}</td><td>${status}</td><td>${action}</td></tr>`;
            },
          )
          .join("");
      }
      function renderProducts() {
        const t = $("productSearch").value.toLowerCase();
        productSuggestions("productCategories", products.map((p) => p.category));
        productSuggestions(
          "productSubcategories",
          products
            .filter((p) => !$("prodCategory").value.trim() || p.category === $("prodCategory").value.trim())
            .map((p) => p.subcategory),
        );
        productSuggestions("productSuppliers", products.map((p) => p.supplier));
        $("productRows").innerHTML = ProductSelection.searchProducts(products, t)
          .map(
            (p) =>
              `<tr><td>${esc(p.part)}</td><td>${esc(p.category)} / ${esc(p.subcategory)}</td><td>${esc(p.description)}</td><td>${esc(p.manufacturer)}</td><td>${esc(p.supplier)}</td><td>${money(p.price)}</td><td>${isAdminRole(profile.role) ? `<button data-edit-product="${p.id}">Edit</button> <button data-delete-product="${p.id}" class="danger">Archive</button>` : ""}</td></tr>`,
          )
          .join("");
        options(
          "stockProduct",
          products.map((p) => ({ value: p.id, label: p.part + " — " + p.description })),
        );
        options(
          "conditionProduct",
          products.map((p) => ({ value: p.id, label: p.part + " — " + p.description })),
        );
        const cats = [...new Set(products.map((p) => p.category))].sort();
        options(
          "cat",
          cats.map((x) => ({ value: x, label: x })),
        );
        renderSubs();
      }
      function renderSubs() {
        const subs = ProductSelection.subcategories(products, $("cat").value);
        options(
          "sub",
          subs.map((x) => ({ value: x, label: x })),
        );
        renderPicks();
      }
      let quoteProductPicker = null;
      function renderPicks() {
        options(
          "pickProduct",
          ProductSelection.filterProducts(products, {
            query: $("quoteProductSearch").value,
            category: $("cat").value,
            subcategory: $("sub").value,
          })
            .map((p) => ({ value: p.id, label: p.part + " — " + p.description })),
        );
        quoteProductPicker?.refresh();
      }
      $("cat").onchange = () => {
        quoteProductPicker?.clear();
        renderSubs();
      };
      $("sub").onchange = () => {
        quoteProductPicker?.clear();
        renderPicks();
      };
      $("productSearch").oninput = renderProducts;
      $("prodCategory").addEventListener("input", renderProducts);
      quoteProductPicker = ProductSelection.createPicker({
        inputId: "quoteProductSearch",
        resultsId: "quoteProductResults",
        detailsId: "quoteProductDetails",
        getProducts: () =>
          ProductSelection.filterProducts(products, {
            category: $("cat").value,
            subcategory: $("sub").value,
          }),
        onSelect: (product) => ($("pickProduct").value = product?.id || ""),
      });
      $("productRows").onclick = (e) => {
        const id = e.target.dataset.editProduct || e.target.dataset.deleteProduct;
        if (!id) return;
        const p = products.find((x) => x.id === id);
        if (e.target.dataset.editProduct) {
          editProduct = id;
          ["Part", "Category", "Sub", "Description", "Manufacturer", "Supplier", "Price"].forEach(
            (field, i) =>
              ($("prod" + field).value = [
                p.part,
                p.category,
                p.subcategory,
                p.description,
                p.manufacturer,
                p.supplier,
                p.price,
              ][i]),
          );
        } else
          safe(async () => {
            if (!confirm("Archive this product? Historical quotes and stock records will remain."))
              return;
            checked(await db.from("products").update({ active: false }).eq("id", id));
            await refresh();
          });
      };
      $("resetProduct").onclick = () => {
        editProduct = null;
        ["Part", "Category", "Sub", "Description", "Manufacturer", "Supplier", "Price"].forEach(
          (f) => ($("prod" + f).value = ""),
        );
      };
      $("saveProduct").onclick = () =>
        safe(async () => {
          if (!isAdminRole()) throw Error("Admin required");
          const row = {
            part: $("prodPart").value.trim(),
            category: $("prodCategory").value.trim(),
            subcategory: $("prodSub").value.trim(),
            description: $("prodDescription").value.trim(),
            manufacturer: $("prodManufacturer").value.trim() || null,
            supplier: $("prodSupplier").value.trim(),
            price: Number($("prodPrice").value),
          };
          if (!row.part || !row.description || !Number.isFinite(row.price) || row.price < 0)
            throw Error("Part, description and valid price required");
          if (editProduct) checked(await db.from("products").update(row).eq("id", editProduct));
          else checked(await db.from("products").insert(row));
          $("resetProduct").click();
          await refresh();
          notify("Product saved");
        });
      function renderCustomers() {
        options(
          "quoteCustomer",
          customers.map((c) => ({ value: c.id, label: c.name })),
        );
        $("customerRows").innerHTML = customers
          .map(
            (c) =>
              `<tr><td>${esc(c.name)}</td><td>${esc(c.contact)}</td><td>${esc(c.email)}</td><td>${esc(c.phone)}</td><td><button data-edit-customer="${c.id}">Edit</button></td></tr>`,
          )
          .join("");
      }
      $("customerRows").onclick = (e) => {
        const id = e.target.dataset.editCustomer;
        if (!id) return;
        const c = customers.find((x) => x.id === id);
        editCustomer = id;
        ["Name", "Contact", "Email", "Phone", "Address", "Notes"].forEach(
          (f) => ($("cust" + f).value = c[f.toLowerCase()] || ""),
        );
      };
      $("resetCustomer").onclick = () => {
        editCustomer = null;
        ["Name", "Contact", "Email", "Phone", "Address", "Notes"].forEach(
          (f) => ($("cust" + f).value = ""),
        );
      };
      $("saveCustomer").onclick = () =>
        safe(async () => {
          const row = Object.fromEntries(
            ["name", "contact", "email", "phone", "address", "notes"].map((f) => [
              f,
              $("cust" + f[0].toUpperCase() + f.slice(1)).value.trim(),
            ]),
          );
          if (!row.name) throw Error("Customer name required");
          if (editCustomer) checked(await db.from("customers").update(row).eq("id", editCustomer));
          else checked(await db.from("customers").insert(row));
          $("resetCustomer").click();
          await refresh();
          notify("Customer saved");
        });
      $("addLine").onclick = () => {
        const p = products.find((p) => p.id === $("pickProduct").value),
          qty = Number($("pickQty").value);
        if (!p || !Number.isSafeInteger(qty) || qty <= 0)
          return notify("Select a product and positive quantity", true);
        lines.push({
          product_id: p.id,
          part: p.part,
          description: p.description,
          supplier: p.supplier,
          qty,
          cost: Number(p.price),
        });
        renderLines();
      };
