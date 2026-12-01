
      const $ = (id) => document.getElementById(id);
      const SUPABASE_CONFIG = window.QUOTE_STUDIO_SUPABASE_CONFIG;
      const PRODUCTION_PROJECT_REF = "fssyblwhkqfarpbjujsb";
      const validProjectRef = (value) => /^[a-z0-9]{20}$/.test(value);
      const configError = (message) => {
        const error = $("message");
        error.textContent = message;
        error.style.display = "block";
        error.style.background = "#702c36";
        throw Error(message);
      };
      if (
        !SUPABASE_CONFIG ||
        typeof SUPABASE_CONFIG !== "object" ||
        Array.isArray(SUPABASE_CONFIG) ||
        !["production", "staging"].includes(SUPABASE_CONFIG.environment) ||
        !validProjectRef(SUPABASE_CONFIG.projectRef) ||
        typeof SUPABASE_CONFIG.url !== "string" ||
        typeof SUPABASE_CONFIG.publishableKey !== "string" ||
        !/^sb_publishable_[A-Za-z0-9_-]+$/.test(SUPABASE_CONFIG.publishableKey)
      )
        configError("Supabase configuration is missing or malformed. App initialization stopped.");
      let configuredUrl;
      try {
        configuredUrl = new URL(SUPABASE_CONFIG.url);
      } catch {
        configError("Supabase configuration URL is malformed. App initialization stopped.");
      }
      if (
        configuredUrl.protocol !== "https:" ||
        configuredUrl.hostname !== `${SUPABASE_CONFIG.projectRef}.supabase.co` ||
        configuredUrl.origin !== `https://${SUPABASE_CONFIG.projectRef}.supabase.co` ||
        configuredUrl.pathname !== "/" ||
        configuredUrl.search ||
        configuredUrl.hash ||
        (SUPABASE_CONFIG.environment === "production" &&
          SUPABASE_CONFIG.projectRef !== PRODUCTION_PROJECT_REF) ||
        (SUPABASE_CONFIG.environment === "staging" &&
          SUPABASE_CONFIG.projectRef === PRODUCTION_PROJECT_REF)
      )
        configError(
          `Supabase ${SUPABASE_CONFIG.environment} configuration does not match its project reference. App initialization stopped.`,
        );
      if (!window.supabase?.createClient)
        configError("Supabase client library is unavailable. App initialization stopped.");
      const SUPABASE_URL = SUPABASE_CONFIG.url;
      const SUPABASE_PUBLISHABLE_KEY = SUPABASE_CONFIG.publishableKey;
      const inventory2Enabled =
        SUPABASE_CONFIG.environment === "staging" &&
        SUPABASE_CONFIG.projectRef === "bzejwackkozoqqrxfnrz";
      const esc = (s) =>
        String(s ?? "").replace(
          /[&<>"']/g,
          (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c],
        );
      const money = (n) =>
        Number(n || 0).toLocaleString("en-US", { style: "currency", currency: "USD" });
      const db = window.supabase.createClient(SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY);
      // Capture the one-time link type before Supabase processes and cleans the URL.
      const initialLinkType =
        new URLSearchParams(location.hash.slice(1)).get("type") ||
        new URLSearchParams(location.search).get("type");
      let passwordSetupMode = ["recovery", "invite"].includes(initialLinkType);
      function showPasswordSetup() {
        if (!passwordSetupMode) return;
        $("login").classList.add("hidden");
        $("app").classList.add("hidden");
        $("passwordSetup").classList.remove("hidden");
        $("passwordSetupTitle").textContent =
          initialLinkType === "invite" ? "Create your password" : "Set new password";
      }

      let sendQuoteId = null;
      let quoteDefaults = { markup: 20, labor_rate: 75, tax_rate: 8.625, labor_hours: 0 };
      let user = null,
        profile = null,
        products = [],
        customers = [],
        quotes = [],
        projects = [],
        inventory = [],
        movements = [],
        conditionBalances = null,
        conditionMovements = null,
        productTracking = null,
        conditionInventoryError = "",
        movementActors = {},
        team = [],
        lines = [],
        editProduct = null,
        editCustomer = null,
        editQuote = null;
      const isAdminRole = (role = profile?.role) => ["owner", "admin"].includes(role);
      // UI hints only. The database independently enforces these permissions.
      const canManuallyChangeInventory = () =>
        ["owner", "admin", "manager"].includes(profile?.role);
      const canSubmitOwnShiftReport = () =>
        ["owner", "admin", "manager", "supervisor", "user", "employee"].includes(profile?.role);
      const notify = (s, error = false) => {
        const el = $("message");
        el.style.display = "block";
        el.style.background = error ? "#702c36" : "#153b55";
        el.textContent = s;
        setTimeout(() => (el.style.display = "none"), 6000);
      };
      const checked = ({ data, error }) => {
        if (error) throw error;
        return data;
      };
      const safe = async (fn) => {
        try {
          await fn();
        } catch (e) {
          notify(e.message || String(e), true);
          console.error(e);
        }
      };
      async function loadInventoryPages(queryPage) {
        const rows = [];
        const pageSize = 100;
        let total;
        do {
          const result = await queryPage(rows.length, rows.length + pageSize - 1);
          const page = checked(result);
          if (!Array.isArray(page) || !Number.isInteger(result.count))
            throw Error("Inventory row count is unavailable");
          if (total !== undefined && result.count !== total)
            throw Error("Inventory changed while loading; refresh and try again");
          total = result.count;
          if (!page.length && rows.length < total)
            throw Error("Inventory could not be loaded completely");
          rows.push(...page);
        } while (rows.length < total);
        return rows;
      }
      async function loadConditionInventory() {
        const tracking = await loadInventoryPages((from, to) => db
          .from("inventory_product_tracking")
          .select("product_id,tracking_mode", { count: "exact" })
          .order("product_id")
          .range(from, to));
        const balances = await loadInventoryPages((from, to) => db
            .from("inventory_condition_balances")
            .select("product_id,condition,qty,avg_cost,cost_status,products(part,description,active)", { count: "exact" })
            .order("product_id")
            .order("condition")
            .range(from, to));
        const history = checked(await db
          .from("inventory_condition_movements")
          .select("created_at,product_id,condition,movement_type,delta,qty_after,cost_status,reference,actor,products(part)")
          .neq("condition", "legacy_unclassified")
          .order("created_at", { ascending: false })
          .order("id", { ascending: false })
          .limit(100));
        if (!Array.isArray(history)) throw Error("Condition movement history is unavailable");
        return { balances, history, tracking };
      }
      async function refresh() {
        // Persists server-verified Sent/Expired transitions; older databases lack the RPC.
        const syncResult = await db.rpc("sync_estimate_statuses");
        if (syncResult.error) console.warn("Estimate status sync unavailable:", syncResult.error.message);
        [products, customers, quotes, projects, inventory, movements] = await Promise.all([
          inventory2Enabled
            ? loadInventoryPages((from, to) => db.from("products").select("*", { count: "exact" }).eq("active", true).order("part").order("id").range(from, to))
            : db.from("products").select("*").eq("active", true).order("part").then(checked),
          db.from("customers").select("*").order("name").then(checked),
          db.from("quotes").select("*").order("created_at", { ascending: false }).then(checked),
          db.from("projects").select("*").order("name").then(checked),
          inventory2Enabled
            ? loadInventoryPages((from, to) => db.from("inventory").select("*", { count: "exact" }).order("product_id").range(from, to))
            : db.from("inventory").select("*").then(checked),
          db
            .from("stock_movements")
            .select("*")
            .order("created_at", { ascending: false })
            .limit(100)
            .then(checked),
        ]);
        if (inventory2Enabled) {
          conditionBalances = null;
          conditionMovements = null;
          productTracking = null;
          conditionInventoryError = "";
          try {
            const result = await loadConditionInventory();
            conditionBalances = result.balances;
            conditionMovements = result.history;
            productTracking = result.tracking;
          } catch (error) {
            conditionInventoryError = error.message || String(error);
            console.error("Condition inventory unavailable:", error);
          }
        }
        const actorsResult = await db.rpc("inventory_movement_actor_names");
        if (actorsResult.error) {
          console.warn("Movement names unavailable:", actorsResult.error.message);
          movementActors = {};
        } else
          movementActors = Object.fromEntries(
            (actorsResult.data || []).map((r) => [String(r.actor_id), r.display_name]),
          );
        if (isAdminRole()) team = await db.rpc("list_account_approvals").then(checked);
        renderAll();
      }
