(() => {
  const config = window.TRUST_CIRCLE_CONFIG || {};
  const $ = (selector, root = document) => root.querySelector(selector);
  const $$ = (selector, root = document) => [...root.querySelectorAll(selector)];
  const setModalOpen = (modal, isOpen) => {
    const node = typeof modal === "string" ? $(`#${modal}`) : modal;
    node.classList.toggle("open", isOpen);
    node.setAttribute("aria-hidden", String(!isOpen));
  };
  const escapeHTML = value => String(value ?? "").replace(/[&<>"']/g, char => ({
    "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
  })[char]);
  const money = value => `₹${Number(value || 0).toLocaleString("en-IN")}`;
  let supabaseClient;
  let currentUser;
  let profile;
  let activeCommunity;
  let isPlatformAdmin = false;
  let rides = [];
  let orders = [];
  let memberships = [];
  let notifications = [];
  let ratingSummaries = new Map();
  let ratingTarget;
  let chatTarget;
  let realtimeChannel;

  const toast = message => {
    const node = $("#toast");
    node.textContent = message;
    node.classList.add("show");
    clearTimeout(toast.timer);
    toast.timer = setTimeout(() => node.classList.remove("show"), 3200);
  };

  const setBusy = (button, busy, label) => {
    if (!button) return;
    if (busy) {
      button.dataset.originalText = button.textContent;
      button.textContent = label || "Please wait…";
      button.disabled = true;
    } else {
      button.textContent = button.dataset.originalText || button.textContent;
      button.disabled = false;
    }
  };

  async function run(action, successMessage) {
    try {
      const result = await action();
      if (result?.error) throw result.error;
      if (successMessage) toast(successMessage);
      return result?.data ?? result;
    } catch (error) {
      console.error(error);
      toast(error.message || "That action could not be completed. Please try again.");
      return null;
    }
  }

  async function renderReports() {
    if (!isPlatformAdmin) return;
    const { data, error } = await supabaseClient.from("reports").select("*").order("created_at", { ascending: false });
    if (error) return showError(error);
    $("#reportList").innerHTML = data?.length ? data.map(report => `<article class="activity-card report-card">
      <div><span class="community-tag">${escapeHTML(report.target_type)} · ${escapeHTML(report.status)}</span><h3>${escapeHTML(report.reason)}</h3>
      <p>${escapeHTML(report.details || "No additional details")}</p><small>Target: ${escapeHTML(report.target_id)} · Reported ${new Date(report.created_at).toLocaleString()}</small></div>
      ${report.status === "open" ? `<button class="join-button" data-report-status="reviewing" data-report-id="${report.id}">Review</button>` : ""}
      ${["open","reviewing"].includes(report.status) ? `<button class="join-button" data-report-status="resolved" data-report-id="${report.id}">Resolve</button><button class="join-button reject-button" data-report-status="dismissed" data-report-id="${report.id}">Dismiss</button>` : ""}
    </article>`).join("") : `<p class="empty-state">No reports have been filed.</p>`;
  }

  async function updateReportStatus(id, status) {
    const { error } = await supabaseClient.from("reports").update({ status }).eq("id", id);
    if (error) return showError(error);
    await renderReports();
    toast(`Report marked ${status}.`);
  }

  function showAuth(message = "") {
    $("#authGate").hidden = false;
    $("#authMessage").textContent = message;
    $("#appShell").hidden = true;
  }

  function showApp() {
    $("#authGate").hidden = true;
    $("#appShell").hidden = false;
  }

  function showSetupError() {
    $("#authGate").hidden = false;
    $("#authForm").hidden = true;
    $("#setupNotice").hidden = false;
  }

  async function boot() {
    if (!config.supabaseUrl || !config.supabaseAnonKey || !window.supabase?.createClient) {
      showSetupError();
      return;
    }

    supabaseClient = window.supabase.createClient(config.supabaseUrl, config.supabaseAnonKey, {
      auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
    });
    loadPublicFeedback();
    $("#reportList").addEventListener("click", event => {
      const button = event.target.closest("[data-report-status]");
      if (button) updateReportStatus(button.dataset.reportId, button.dataset.reportStatus);
    });

    const { data: { session }, error } = await supabaseClient.auth.getSession();
    if (error) {
      showAuth(error.message);
      return;
    }
    supabaseClient.auth.onAuthStateChange((event, nextSession) => {
      if (event === "SIGNED_IN" && nextSession?.user) {
        currentUser = nextSession.user;
        queueMicrotask(() => loadApp().catch(showError));
      } else if (event === "SIGNED_OUT") {
        currentUser = null;
        profile = null;
        activeCommunity = null;
        showAuth();
      }
    });

    if (session?.user) {
      currentUser = session.user;
      await loadApp();
    } else {
      showAuth();
    }
  }

  async function loadApp() {
    showApp();
    const { data, error } = await supabaseClient.from("profiles").select("*").eq("id", currentUser.id).single();
    if (error) {
      console.error(error);
      showAuth(`Could not load your profile: ${error.message}`);
      return;
    }
    profile = data;
    const adminResult = await supabaseClient.rpc("is_platform_admin");
    if (adminResult.error) throw adminResult.error;
    isPlatformAdmin = Boolean(adminResult.data);
    $("#moderationNav").hidden = !isPlatformAdmin;
    updateProfileHeader();
    await loadMemberships();
    if (!activeCommunity && memberships.length) activeCommunity = memberships[0].community;
    updateCommunityPicker();
    if (activeCommunity) await refreshCommunityData();
    else {
      rides = [];
      orders = [];
      renderAll();
    }
    await loadNotifications();
    await loadMyAppFeedback();
    subscribeToChanges();
  }

  function updateProfileHeader() {
    const name = profile?.display_name || currentUser.user_metadata?.full_name || currentUser.email;
    const initials = name.trim().split(/\s+/).slice(0, 2).map(part => part[0]).join("").toUpperCase();
    $("#profileName").textContent = name;
    $("#profileInitials").textContent = initials;
    $("#welcomeName").textContent = name.split(/\s+/)[0];
    $("#topInitials").textContent = initials;
    $("#circleHerToggle").checked = Boolean(profile?.circle_her_opt_in);
  }

  async function loadMemberships() {
    const { data, error } = await supabaseClient.from("community_members")
      .select("community_id,status,role,communities(id,name,community_type,description,join_mode)")
      .eq("user_id", currentUser.id).eq("status", "active");
    if (error) throw error;
    memberships = (data || []).filter(item => item.communities).map(item => ({ ...item, community: item.communities }));
  }

  function updateCommunityPicker() {
    const select = $("#communitySelect");
    select.innerHTML = memberships.map(({ community }) =>
      `<option value="${community.id}" ${activeCommunity?.id === community.id ? "selected" : ""}>${escapeHTML(community.name)}</option>`
    ).join("");
    $("#communityName").textContent = activeCommunity?.name || "No community joined";
    $("#communityType").textContent = activeCommunity?.community_type || "Join a community to get started";
    $("#headerCommunityName").textContent = activeCommunity?.name || "Trust Circle";
    $("#communityAvatar").textContent = activeCommunity?.name?.slice(0, 2).toUpperCase() || "TC";
    select.hidden = memberships.length < 2;
    const activeMembership = memberships.find(item => item.community.id === activeCommunity?.id);
    $("#reviewCommunityRequests").hidden = activeMembership?.role !== "admin";
  }

  async function refreshCommunityData() {
    if (!activeCommunity) return;
    const [rideResult, orderResult] = await Promise.all([
      supabaseClient.from("rides").select("*,profiles!rides_created_by_fkey(display_name,avatar_url)").eq("community_id", activeCommunity.id).eq("status", "open").gt("departure_at", new Date().toISOString()).order("departure_at"),
      supabaseClient.from("group_orders").select("*,profiles!group_orders_created_by_fkey(display_name,avatar_url)").eq("community_id", activeCommunity.id).eq("status", "open").gt("deadline", new Date().toISOString()).order("deadline")
    ]);
    if (rideResult.error) throw rideResult.error;
    if (orderResult.error) throw orderResult.error;
    rides = rideResult.data || [];
    orders = orderResult.data || [];
    const userIds = [...new Set([...rides, ...orders].map(item => item.created_by))];
    if (userIds.length) {
      const { data: summaries, error: summaryError } = await supabaseClient.rpc("get_rating_summaries", { p_user_ids: userIds });
      if (summaryError) throw summaryError;
      ratingSummaries = new Map((summaries || []).map(item => [item.user_id, item]));
    } else {
      ratingSummaries = new Map();
    }
    renderAll();
  }

  async function loadNotifications() {
    const { data, error } = await supabaseClient.from("notifications").select("*")
      .eq("user_id", currentUser.id).order("created_at", { ascending: false }).limit(25);
    if (error) {
      showError(error);
      return;
    }
    notifications = data || [];
    const unread = notifications.filter(item => !item.read_at).length;
    $("#notificationButton").setAttribute("aria-label", `${unread} unread notifications`);
    $("#notificationButton").classList.toggle("has-unread", unread > 0);
    $("#notificationCount").textContent = unread ? String(unread) : "";
    $("#notificationList").innerHTML = notifications.length ? notifications.map(item =>
      `<button class="notification-item ${item.read_at ? "" : "unread"}" data-notification="${item.id}">
        <strong>${escapeHTML(item.title)}</strong><span>${escapeHTML(item.body)}</span>
        <small>${new Date(item.created_at).toLocaleString()}</small>
      </button>`
    ).join("") : `<p class="empty-state">You're all caught up.</p>`;
  }

  function subscribeToChanges() {
    if (realtimeChannel) supabaseClient.removeChannel(realtimeChannel);
    realtimeChannel = supabaseClient.channel(`trust-circle-${currentUser.id}`)
      .on("postgres_changes", { event: "*", schema: "public", table: "rides" }, () => refreshCommunityData().catch(showError))
      .on("postgres_changes", { event: "*", schema: "public", table: "group_orders" }, () => refreshCommunityData().catch(showError))
      .on("postgres_changes", { event: "*", schema: "public", table: "notifications", filter: `user_id=eq.${currentUser.id}` }, () => loadNotifications())
      .on("postgres_changes", { event: "INSERT", schema: "public", table: "activity_messages" }, () => {
        if (chatTarget) loadActivityMessages().catch(showError);
      })
      .subscribe();
  }

  function showError(error) {
    console.error(error);
    toast(error.message || "Could not refresh data.");
  }

  function formatDateTime(value) {
    return new Date(value).toLocaleString(undefined, { weekday: "short", month: "short", day: "numeric", hour: "numeric", minute: "2-digit" });
  }

  function ratingLabel(userId) {
    const summary = ratingSummaries.get(userId);
    return summary ? `★ ${Number(summary.average_stars).toFixed(1)} · ${summary.rating_count} rating${summary.rating_count === 1 ? "" : "s"}` : "No shared ratings yet";
  }

  function rideCard(ride) {
    const host = ride.profiles?.display_name || "Community member";
    const isOwner = ride.created_by === currentUser.id;
    return `<article class="ride-card">
      <div class="card-top"><span class="community-tag">${escapeHTML(activeCommunity?.name || "Community")}</span><span class="verified">${ride.women_only ? "◇ Circle Her" : "Community member"}</span></div>
      <h3 class="listing-title">${escapeHTML(ride.title)}</h3>
      <div class="route-line"><span class="route-point"></span><div class="route-names"><div><strong>${escapeHTML(ride.from_location)}</strong><small>FROM</small></div><span class="route-arrow">→</span><div style="text-align:right"><strong>${escapeHTML(ride.to_location)}</strong><small>TO</small></div></div><span class="route-point end"></span></div>
      <div class="card-divider"></div>
      <div class="card-details"><span>◷ ${formatDateTime(ride.departure_at)}</span><span>♙ ${ride.seats_total - ride.seats_taken} seats</span><span>${ride.price_per_person == null ? "Cost TBD" : `${money(ride.price_per_person)}/person`}</span></div>
      <div class="card-bottom"><div class="host"><div class="host-avatar">${escapeHTML(host[0]?.toUpperCase() || "?")}</div><div><strong>${escapeHTML(host)}</strong><small>${escapeHTML(ratingLabel(ride.created_by))}</small></div></div>
      ${isOwner ? `<div class="owner-actions"><button class="join-button secondary-button" data-edit-ride="${ride.id}">Edit</button><button class="join-button secondary-button" data-cancel-ride="${ride.id}">Cancel</button></div>` : `<button class="join-button" data-join-ride="${ride.id}" ${ride.seats_taken >= ride.seats_total ? "disabled" : ""}>${ride.seats_taken >= ride.seats_total ? "Full" : "Request seat"}</button>`}</div>
      <div class="listing-actions"><button class="report-link" data-report-type="ride" data-report-id="${ride.id}">Report listing</button>${isOwner ? "" : `<button class="report-link" data-block-user="${ride.created_by}">Block organiser</button>`}</div>
    </article>`;
  }

  function orderCard(order) {
    const host = order.profiles?.display_name || "Community member";
    const isOwner = order.created_by === currentUser.id;
    const share = Math.ceil(Number(order.estimated_total || 0) / Math.max(order.participants_count || 1, 1));
    const pct = Math.min(100, Math.round((order.participants_count / order.participant_limit) * 100));
    return `<article class="order-card"><div class="order-banner ${order.order_type === "food" ? "food" : ""}">${order.order_type === "food" ? "🍕" : "🧺"}</div><div class="order-content">
      <span class="community-tag">${escapeHTML(order.store_name)} · ${order.women_only ? "Circle Her" : order.order_type}</span><h3>${escapeHTML(order.title)}</h3>
      <p>Organised by ${escapeHTML(host)} · ${ratingLabel(order.created_by)}</p><p>${formatDateTime(order.deadline)} · ${escapeHTML(order.delivery_location)}</p>
      <p>${escapeHTML(order.details || "")}</p><div class="order-progress"><span style="width:${pct}%"></span></div><div class="progress-label"><span>${order.participants_count} of ${order.participant_limit} participants</span><span>${pct}%</span></div>
      <div class="order-cost"><div><small>Estimated amount per person</small><strong>${money(share)}</strong></div>
      ${isOwner ? `<div class="owner-actions"><button class="order-manage" data-edit-order="${order.id}">Edit</button><button class="order-manage" data-close-order="${order.id}">Close</button></div>` : `<button data-join-order="${order.id}" ${order.participants_count >= order.participant_limit ? "disabled" : ""}>${order.participants_count >= order.participant_limit ? "Full" : "Request to join"}</button>`}
      </div><div class="listing-actions"><button class="report-link" data-report-type="group_order" data-report-id="${order.id}">Report listing</button>${isOwner ? "" : `<button class="report-link" data-block-user="${order.created_by}">Block organiser</button>`}</div>
    </div></article>`;
  }

  function renderAll() {
    renderRides();
    renderOrders();
    renderActivity();
    $("#rideCount").textContent = String(rides.filter(item => item.seats_taken < item.seats_total).length);
    $("#orderCount").textContent = String(orders.length);
    $("#circleStat").textContent = activeCommunity ? activeCommunity.name.slice(0, 2).toUpperCase() : "—";
    $("#rideCommunityLabel").textContent = activeCommunity ? `Shared within ${activeCommunity.name}` : "Join a community to see rides";
  }

  function renderRides() {
    const search = ($("#rideSearch").value || "").trim().toLowerCase();
    const filtered = rides.filter(ride => `${ride.title} ${ride.from_location} ${ride.to_location}`.toLowerCase().includes(search));
    $("#rideList").innerHTML = filtered.length ? filtered.map(rideCard).join("") : `<div class="empty-state">No rides found in this community. Be the first to offer one.</div>`;
    $("#rideResultsCount").textContent = `${filtered.length} ride${filtered.length === 1 ? "" : "s"}`;
    $("#homeRides").innerHTML = rides.slice(0, 3).map(ride => `<div class="compact-item"><div class="compact-icon">↗</div><div><strong>${escapeHTML(ride.to_location)}</strong><small>${escapeHTML(ride.from_location)} · ${formatDateTime(ride.departure_at)}</small></div><div class="compact-meta">${ride.seats_total - ride.seats_taken} seats<br>${ride.price_per_person == null ? "TBD" : money(ride.price_per_person)}</div></div>`).join("") || `<p class="empty-state">No community rides yet.</p>`;
  }

  function renderOrders() {
    const search = ($("#orderSearch")?.value || "").trim().toLowerCase();
    const filtered = orders.filter(order => `${order.title} ${order.store_name} ${order.delivery_location}`.toLowerCase().includes(search));
    $("#orderList").innerHTML = filtered.length ? filtered.map(orderCard).join("") : `<div class="empty-state">No open orders found. Create the first one for your community.</div>`;
    $("#homeOrders").innerHTML = orders.slice(0, 3).map(order => `<div class="compact-item"><div class="compact-icon">${order.order_type === "food" ? "🍕" : "🧺"}</div><div><strong>${escapeHTML(order.title)}</strong><small>${order.participants_count}/${order.participant_limit} joined · ${formatDateTime(order.deadline)}</small></div><div class="compact-meta">${money(Math.ceil(Number(order.estimated_total || 0) / Math.max(order.participants_count, 1)))}<br>approx.</div></div>`).join("") || `<p class="empty-state">No open orders yet.</p>`;
  }

  async function renderActivity() {
    if (!currentUser) return;
    const [rideResult, orderResult, pendingRideResult, pendingOrderResult, membershipResult, reviewResult, chatsResult] = await Promise.all([
      supabaseClient.from("ride_participants").select("id,status,created_at,rides(id,title,from_location,to_location,departure_at,created_by,profiles!rides_created_by_fkey(display_name))").eq("user_id", currentUser.id).order("created_at", { ascending: false }),
      supabaseClient.from("order_participants").select("id,status,preferences,created_at,group_orders(id,title,store_name,deadline,created_by,profiles!group_orders_created_by_fkey(display_name))").eq("user_id", currentUser.id).order("created_at", { ascending: false }),
      supabaseClient.from("ride_participants").select("id,user_id,status,created_at,profiles!ride_participants_user_id_fkey(display_name),rides!inner(id,title,created_by)").eq("status", "pending"),
      supabaseClient.from("order_participants").select("id,user_id,status,preferences,created_at,profiles!order_participants_user_id_fkey(display_name),group_orders!inner(id,title,created_by)").eq("status", "pending"),
      supabaseClient.from("community_members").select("status,created_at,communities(name)").eq("user_id", currentUser.id).neq("status", "active"),
      supabaseClient.rpc("get_review_partners"),
      supabaseClient.rpc("get_activity_chats")
    ]);
    if (rideResult.error) return showError(rideResult.error);
    if (orderResult.error) return showError(orderResult.error);
    if (pendingRideResult.error) return showError(pendingRideResult.error);
    if (pendingOrderResult.error) return showError(pendingOrderResult.error);
    if (membershipResult.error) return showError(membershipResult.error);
    if (reviewResult.error) return showError(reviewResult.error);
    if (chatsResult.error) return showError(chatsResult.error);
    const rows = [
      ...(rideResult.data || []).map(item => ({ ...item, type: "Ride", listing: item.rides })),
      ...(orderResult.data || []).map(item => ({ ...item, type: "Order", listing: item.group_orders }))
    ].filter(item => item.listing).sort((a, b) => new Date(b.created_at) - new Date(a.created_at));
    $("#communityMemberships").innerHTML = (membershipResult.data || []).map(item => `<article class="activity-card"><div><span class="community-tag">Community</span><h3>${escapeHTML(item.communities?.name || "Community")}</h3><small>Membership request ${escapeHTML(item.status)} · ${new Date(item.created_at).toLocaleDateString()}</small></div></article>`).join("");
    renderActivityChats(chatsResult.data || []);
    $("#activityList").innerHTML = rows.length ? rows.map(item => `<article class="activity-card"><div><span class="community-tag">${item.type}</span><h3>${escapeHTML(item.listing.title)}</h3><p>${item.type === "Ride" ? `${escapeHTML(item.listing.from_location)} → ${escapeHTML(item.listing.to_location)}` : escapeHTML(item.listing.store_name)}</p><small>Organiser: ${escapeHTML(item.listing.profiles?.display_name || "Community member")}</small>${item.type === "Order" && item.preferences ? `<small>My order details: ${escapeHTML(item.preferences)}</small>` : ""}</div><span class="status-pill status-${item.status}">${escapeHTML(item.status)}</span><button class="join-button" data-leave-type="${item.type.toLowerCase()}" data-leave-id="${item.id}" ${["withdrawn","cancelled","rejected"].includes(item.status) ? "disabled" : ""}>Leave</button></article>`).join("") : `<p class="empty-state">You haven't requested to join any rides or orders yet.</p>`;
    const requests = [
      ...(pendingRideResult.data || []).filter(item => item.rides?.created_by === currentUser.id).map(item => ({ ...item, type: "ride", listing: item.rides })),
      ...(pendingOrderResult.data || []).filter(item => item.group_orders?.created_by === currentUser.id).map(item => ({ ...item, type: "order", listing: item.group_orders }))
    ];
    $("#organizerRequests").innerHTML = requests.length ? requests.map(item => `<article class="activity-card"><div><span class="community-tag">${item.type === "ride" ? "Ride" : "Order"}</span><h3>${escapeHTML(item.profiles?.display_name || "Community member")} requested to join</h3><p>${escapeHTML(item.listing.title)}</p>${item.type === "order" && item.preferences ? `<small>Order details: ${escapeHTML(item.preferences)}</small>` : ""}<small>${new Date(item.created_at).toLocaleString()}</small></div><button class="join-button" data-request-action="approved" data-request-type="${item.type}" data-request-id="${item.id}">Approve</button><button class="join-button reject-button" data-request-action="rejected" data-request-type="${item.type}" data-request-id="${item.id}">Decline</button></article>`).join("") : `<p class="empty-state">No pending requests for your listings.</p>`;
    renderReviewPartners(reviewResult.data || []);
  }

  function renderActivityChats(chats) {
    $("#activityChats").innerHTML = chats.length ? chats.map(chat => `<article class="activity-card">
      <div><span class="community-tag">${chat.listing_type === "ride" ? "Ride" : "Order"} · ${escapeHTML(chat.listing_title)}</span>
      <h3>${escapeHTML(chat.other_name)}</h3><small>${formatDateTime(chat.activity_at)}</small></div>
      <button class="join-button" data-open-chat="${escapeHTML(JSON.stringify(chat))}">Open private chat</button>
    </article>`).join("") : `<p class="empty-state">Chats appear here after an organiser approves your ride or order request.</p>`;
  }

  async function openActivityChat(target) {
    chatTarget = target;
    $("#chatModalTitle").textContent = target.other_name;
    $("#chatActivityLabel").textContent = `${target.listing_type === "ride" ? "RIDE" : "ORDER"} · ${target.listing_title}`;
    $("#chatPartnerLabel").textContent = "Private one-to-one chat with your approved activity partner";
    $("#chatMessages").innerHTML = `<p class="empty-state">Loading messages...</p>`;
    setModalOpen("chatModal", true);
    await Promise.all([loadActivityMessages(), loadContactExchange()]);
  }

  async function loadActivityMessages() {
    if (!chatTarget) return;
    const { data, error } = await supabaseClient.from("activity_messages")
      .select("sender_id,recipient_id,body,created_at")
      .eq("listing_type", chatTarget.listing_type)
      .eq("listing_id", chatTarget.listing_id)
      .or(`and(sender_id.eq.${currentUser.id},recipient_id.eq.${chatTarget.other_user_id}),and(sender_id.eq.${chatTarget.other_user_id},recipient_id.eq.${currentUser.id})`)
      .order("created_at", { ascending: true })
      .limit(100);
    if (error) {
      $("#chatMessages").innerHTML = `<p class="empty-state">Could not load messages. ${escapeHTML(error.message)}</p>`;
      return;
    }
    $("#chatMessages").innerHTML = data?.length ? data.map(message => `<article class="chat-message ${message.sender_id === currentUser.id ? "sent" : "received"}">
      <p>${escapeHTML(message.body)}</p><time>${new Date(message.created_at).toLocaleString()}</time>
    </article>`).join("") : `<p class="empty-state">No messages yet. Send a note to coordinate your activity.</p>`;
    $("#chatMessages").scrollTop = $("#chatMessages").scrollHeight;
  }

  async function sendChatMessage(event) {
    event.preventDefault();
    if (!chatTarget) return;
    const form = event.currentTarget;
    const body = new FormData(form).get("body").toString().trim();
    if (!body) return;
    const { error } = await supabaseClient.rpc("send_activity_message", {
      p_listing_type: chatTarget.listing_type,
      p_listing_id: chatTarget.listing_id,
      p_recipient_id: chatTarget.other_user_id,
      p_body: body
    });
    if (error) return showError(error);
    form.reset();
    await loadActivityMessages();
    await loadNotifications();
  }

  async function loadContactExchange() {
    if (!chatTarget) return;
    const { data, error } = await supabaseClient.rpc("get_contact_exchange", {
      p_listing_type: chatTarget.listing_type,
      p_listing_id: chatTarget.listing_id,
      p_other_user_id: chatTarget.other_user_id
    });
    if (error) {
      $("#contactExchange").innerHTML = `<p class="contact-status">Contact sharing could not be loaded. ${escapeHTML(error.message)}</p>`;
      return;
    }
    const status = data?.[0] || {};
    if (status.my_consented && status.other_consented) {
      $("#contactExchange").innerHTML = `<div class="contact-status"><strong>Contact exchange is active</strong><p>${escapeHTML(chatTarget.other_name)}'s phone: <a href="tel:${escapeHTML(status.other_phone)}">${escapeHTML(status.other_phone)}</a></p><small>Both agreed. A number already seen cannot be recalled; share carefully.</small><button class="text-link" data-contact-action="withdraw">Stop future sharing</button></div>`;
    } else if (status.my_consented) {
      $("#contactExchange").innerHTML = `<div class="contact-status"><strong>Waiting for ${escapeHTML(chatTarget.other_name)}</strong><p>Your number stays private until they agree too.</p><button class="text-link" data-contact-action="withdraw">Withdraw my consent</button></div>`;
    } else if (status.other_consented) {
      $("#contactExchange").innerHTML = `<div class="contact-status"><strong>${escapeHTML(chatTarget.other_name)} wants to exchange phone numbers</strong><p>Your number will be shared only if you agree. Both people must have saved a number.</p><button class="join-button" data-contact-action="accept">Agree to exchange</button></div>`;
    } else {
      $("#contactExchange").innerHTML = `<div class="contact-status"><strong>Optional phone exchange</strong><p>Both people must save a number and explicitly agree before either number is shown. Set yours in Trust & privacy first.</p><button class="join-button" data-contact-action="request">Request phone exchange</button></div>`;
    }
  }

  async function updateContactExchange(action) {
    if (!chatTarget) return;
    let result;
    if (action === "request") {
      result = await supabaseClient.rpc("request_contact_exchange", {
        p_listing_type: chatTarget.listing_type,
        p_listing_id: chatTarget.listing_id,
        p_other_user_id: chatTarget.other_user_id
      });
    } else {
      result = await supabaseClient.rpc("respond_contact_exchange", {
        p_listing_type: chatTarget.listing_type,
        p_listing_id: chatTarget.listing_id,
        p_other_user_id: chatTarget.other_user_id,
        p_share: action === "accept"
      });
    }
    if (result.error) return showError(result.error);
    await loadContactExchange();
    await loadNotifications();
    toast(action === "withdraw" ? "Your contact-sharing consent was withdrawn." : "Contact-sharing preference saved.");
  }

  async function loadPublicFeedback() {
    const { data, error } = await supabaseClient.rpc("list_public_feedback");
    if (error) {
      console.error(error);
      ["#authPublicFeedbackList", "#appPublicFeedbackList"].forEach(selector => {
        const node = $(selector);
        if (node) node.innerHTML = `<p class="empty-state">User feedback could not be loaded.</p>`;
      });
      return;
    }
    const renderReviews = reviews => reviews?.length ? reviews.map(item => `<article class="public-review">
      <div class="public-review-heading"><strong>${escapeHTML(item.first_name)}</strong><span>${"★".repeat(item.stars)}${"☆".repeat(5 - item.stars)}</span></div>
      <p>${escapeHTML(item.comment)}</p><time>${new Date(item.created_at).toLocaleDateString()}</time>
    </article>`).join("") : `<p class="empty-state">No public reviews yet. Be the first to share feedback.</p>`;
    $("#authPublicFeedbackList").innerHTML = renderReviews(data?.slice(0, 3));
    $("#appPublicFeedbackList").innerHTML = renderReviews(data);
  }

  async function loadMyAppFeedback() {
    const { data, error } = await supabaseClient.rpc("get_my_app_feedback");
    if (error) return showError(error);
    const previous = data?.[0];
    if (!previous) return;
    const form = $("#appFeedbackForm");
    form.elements.stars.value = String(previous.stars);
    form.elements.comment.value = previous.comment;
    $("#publishAppFeedback").checked = previous.is_public;
  }

  async function submitAppFeedback(event) {
    event.preventDefault();
    const form = event.currentTarget;
    const values = new FormData(form);
    const publish = $("#publishAppFeedback").checked;
    if (publish && !window.confirm("Publish this review with your first name so anyone can read it, including people who are not signed in?")) return;
    const { error } = await supabaseClient.rpc("submit_app_feedback", {
      p_stars: Number(values.get("stars")),
      p_comment: values.get("comment").toString().trim(),
      p_publish: publish
    });
    if (error) return showError(error);
    await Promise.all([loadPublicFeedback(), loadMyAppFeedback()]);
    toast(publish ? "Your public review was published." : "Your private feedback was saved.");
  }

  function renderReviewPartners(partners) {
    $("#reviewPartners").innerHTML = partners.length ? partners.map(partner => {
      let action;
      let state;
      if (partner.already_rated) {
        action = `<span class="status-pill">Rated ✓</span>`;
        state = "You have submitted your rating.";
      } else if (partner.my_confirmed && partner.other_confirmed) {
        action = `<button class="join-button" data-rate-partner="${escapeHTML(JSON.stringify(partner))}">Give stars</button>`;
        state = "Both confirmed this activity. You can rate each other.";
      } else if (partner.my_confirmed) {
        action = `<button class="join-button" disabled>Waiting for confirmation</button>`;
        state = "You confirmed. Waiting for the other person.";
      } else {
        action = `<button class="join-button" data-confirm-partner="${escapeHTML(JSON.stringify(partner))}">Confirm shared activity</button>`;
        state = partner.other_confirmed ? "They confirmed. Confirm too to unlock ratings." : "Confirm only if you really shared this activity.";
      }
      return `<article class="activity-card"><div><span class="community-tag">${partner.listing_type === "ride" ? "Ride" : "Order"} · ${escapeHTML(partner.listing_title)}</span><h3>${escapeHTML(partner.other_name)}</h3><small>${escapeHTML(state)}</small></div>${action}</article>`;
    }).join("") : `<p class="empty-state">After a past activity with an approved participant, you can mutually confirm it here and exchange a rating.</p>`;
  }

  function go(view) {
    $$(".view").forEach(section => section.classList.toggle("active", section.id === `${view}View`));
    $$(".nav-link").forEach(button => button.classList.toggle("active", button.dataset.view === view));
    $("#breadcrumbCurrent").textContent = ({ home: "Overview", rides: "Shared rides", orders: "Shared orders", trust: "Trust & privacy", activity: "My activity", moderation: "Reports" })[view];
    window.scrollTo({ top: 0, behavior: "smooth" });
    if (view === "moderation") renderReports();
  }

  async function canPublishInCommunity(womenOnly, listingName) {
    const { data: membership, error } = await supabaseClient.from("community_members")
      .select("status")
      .eq("community_id", activeCommunity.id)
      .eq("user_id", currentUser.id)
      .maybeSingle();
    if (error) {
      showError(error);
      return false;
    }
    if (membership?.status !== "active") {
      toast(`You need active membership in this community before publishing a ${listingName}.`);
      return false;
    }
    if (womenOnly && !profile?.circle_her_opt_in) {
      toast(`Enable Circle Her in Trust & privacy before creating a Circle Her ${listingName}.`);
      return false;
    }
    return true;
  }

  function localDateTimeValue(value) {
    const date = new Date(value);
    return new Date(date.getTime() - date.getTimezoneOffset() * 60000).toISOString().slice(0, 16);
  }

  function prepareRideEditor(ride) {
    const form = $("#rideForm");
    form.reset();
    delete form.dataset.editId;
    $("#rideModalTitle").textContent = "Offer a ride";
    $("#saveRideButton").textContent = "Publish ride";
    if (ride) {
      form.elements.title.value = ride.title;
      form.elements.from.value = ride.from_location;
      form.elements.to.value = ride.to_location;
      form.elements.date.value = localDateTimeValue(ride.departure_at).slice(0, 10);
      form.elements.time.value = localDateTimeValue(ride.departure_at).slice(11, 16);
      form.elements.seats.value = ride.seats_total;
      form.elements.price.value = ride.price_per_person ?? "";
      form.elements.note.value = ride.note || "";
      $("#rideWomenOnly").checked = ride.women_only;
      form.dataset.editId = ride.id;
      $("#rideModalTitle").textContent = "Edit ride";
      $("#saveRideButton").textContent = "Save changes";
    }
    setModalOpen("rideModal", true);
  }

  function prepareOrderEditor(order) {
    const form = $("#orderForm");
    form.reset();
    delete form.dataset.editId;
    $("#orderModalTitle").textContent = "Create an order";
    $("#saveOrderButton").textContent = "Publish order";
    if (order) {
      form.elements.title.value = order.title;
      form.elements.kind.value = order.order_type;
      form.elements.store.value = order.store_name;
      form.elements.location.value = order.delivery_location;
      form.elements.deadline.value = localDateTimeValue(order.deadline);
      form.elements.goal.value = order.participant_limit;
      form.elements.amount.value = order.estimated_total ?? "";
      form.elements.details.value = order.details || "";
      $("#orderWomenOnly").checked = order.women_only;
      form.dataset.editId = order.id;
      $("#orderModalTitle").textContent = "Edit order";
      $("#saveOrderButton").textContent = "Save changes";
    }
    setModalOpen("orderModal", true);
  }

  async function createRide(event) {
    event.preventDefault();
    if (!activeCommunity) return toast("Join a community before publishing a ride.");
    const form = event.currentTarget;
    const values = Object.fromEntries(new FormData(form));
    const departureAt = new Date(`${values.date}T${values.time}`);
    if (!Number.isFinite(departureAt.getTime()) || departureAt <= new Date()) return toast("Choose a departure time in the future.");
    const womenOnly = $("#rideWomenOnly").checked;
    if (!await canPublishInCommunity(womenOnly, "ride")) return;
    const editId = form.dataset.editId;
    const result = editId
      ? await supabaseClient.rpc("update_ride", {
        p_ride_id: editId, p_title: values.title.trim(), p_from_location: values.from.trim(),
        p_to_location: values.to.trim(), p_departure_at: departureAt.toISOString(),
        p_seats_total: Number(values.seats), p_price_per_person: values.price === "" ? null : Number(values.price),
        p_note: values.note.trim() || null, p_women_only: womenOnly
      })
      : await supabaseClient.from("rides").insert({
        community_id: activeCommunity.id, created_by: currentUser.id, title: values.title.trim(),
        from_location: values.from.trim(), to_location: values.to.trim(), departure_at: departureAt.toISOString(),
        seats_total: Number(values.seats), price_per_person: values.price === "" ? null : Number(values.price),
        note: values.note.trim() || null, women_only: womenOnly
      });
    const { error } = result;
    if (error) {
      if (error.code === "42501" || error.message?.includes("row-level security")) {
        return toast("Supabase rejected this ride. Check that you are an active member, Circle Her is enabled for restricted rides, and the rides INSERT policy from supabase/schema.sql is installed.");
      }
      return showError(error);
    }
    form.reset();
    delete form.dataset.editId;
    setModalOpen("rideModal", false);
    await refreshCommunityData();
    go("rides");
    toast(editId ? "Ride updated." : "Ride published to your community.");
  }

  async function createOrder(event) {
    event.preventDefault();
    if (!activeCommunity) return toast("Join a community before publishing an order.");
    const form = event.currentTarget;
    const values = Object.fromEntries(new FormData(form));
    const deadline = new Date(values.deadline);
    if (!Number.isFinite(deadline.getTime()) || deadline <= new Date()) return toast("Choose a future order deadline.");
    if (!await canPublishInCommunity($("#orderWomenOnly").checked, "order")) return;
    const editId = form.dataset.editId;
    const result = editId
      ? await supabaseClient.rpc("update_group_order", {
        p_order_id: editId, p_title: values.title.trim(), p_order_type: values.kind,
        p_store_name: values.store.trim(), p_delivery_location: values.location.trim(),
        p_details: values.details.trim() || null, p_deadline: deadline.toISOString(),
        p_participant_limit: Number(values.goal), p_estimated_total: Number(values.amount),
        p_women_only: $("#orderWomenOnly").checked
      })
      : await supabaseClient.from("group_orders").insert({
        community_id: activeCommunity.id, created_by: currentUser.id, title: values.title.trim(),
        order_type: values.kind, store_name: values.store.trim(), delivery_location: values.location.trim(),
        details: values.details.trim() || null, deadline: deadline.toISOString(),
        participant_limit: Number(values.goal), estimated_total: Number(values.amount),
        women_only: $("#orderWomenOnly").checked
      });
    const { error } = result;
    if (error) return showError(error);
    form.reset();
    delete form.dataset.editId;
    setModalOpen("orderModal", false);
    await refreshCommunityData();
    go("orders");
    toast(editId ? "Order updated." : "Group order published to your community.");
  }

  async function joinListing(type, id) {
    const preferences = type === "order" ? window.prompt("Optional: add your order preferences or items. Leave blank to skip:", "") : null;
    if (type === "order" && preferences === null) return;
    const { error } = await supabaseClient.rpc("join_listing", { p_listing_type: type, p_listing_id: id, p_preferences: preferences?.trim() || null });
    if (error) return showError(error);
    await refreshCommunityData();
    await renderActivity();
    toast("Your participation request was sent.");
  }

  async function withdrawParticipation(type, id) {
    const { error } = await supabaseClient.rpc("leave_listing", { p_listing_type: type, p_participation_id: id });
    if (error) return showError(error);
    await refreshCommunityData();
    await renderActivity();
    toast("Your participation was withdrawn.");
  }

  async function cancelListing(table, id) {
    const confirmed = window.confirm("Cancel this listing? Participants will be notified.");
    if (!confirmed) return;
    const listingType = table === "rides" ? "ride" : "order";
    const { error } = await supabaseClient.rpc("cancel_listing", { p_listing_type: listingType, p_listing_id: id });
    if (error) return showError(error);
    await refreshCommunityData();
    toast("Listing cancelled.");
  }

  async function setParticipationStatus(type, id, status) {
    const { error } = await supabaseClient.rpc("manage_participation", { p_listing_type: type, p_participation_id: id, p_new_status: status });
    if (error) return showError(error);
    await refreshCommunityData();
    await loadNotifications();
    await renderActivity();
    toast(`Request ${status}.`);
  }

  async function confirmSharedActivity(partner) {
    const confirmed = window.confirm(`Confirm that you shared "${partner.listing_title}" with ${partner.other_name}?`);
    if (!confirmed) return;
    const { error } = await supabaseClient.rpc("confirm_shared_activity", {
      p_listing_type: partner.listing_type,
      p_listing_id: partner.listing_id,
      p_other_user_id: partner.other_user_id
    });
    if (error) return showError(error);
    await renderActivity();
    await loadNotifications();
    toast("Your confirmation was saved.");
  }

  function openRatingForm(partner) {
    ratingTarget = partner;
    $("#ratingPersonLabel").textContent = `${partner.other_name} · ${partner.listing_title}`;
    $("#ratingForm").reset();
    setModalOpen("ratingModal", true);
  }

  async function submitRating(event) {
    event.preventDefault();
    if (!ratingTarget) return;
    const values = Object.fromEntries(new FormData(event.currentTarget));
    const { error } = await supabaseClient.rpc("submit_member_rating", {
      p_listing_type: ratingTarget.listing_type,
      p_listing_id: ratingTarget.listing_id,
      p_ratee_id: ratingTarget.other_user_id,
      p_stars: Number(values.stars),
      p_comment: values.comment.trim() || null
    });
    if (error) return showError(error);
    setModalOpen("ratingModal", false);
    ratingTarget = null;
    await renderActivity();
    await refreshCommunityData();
    await loadNotifications();
    toast("Your rating was submitted.");
  }

  async function submitReport(type, id) {
    const reason = window.prompt("Briefly describe the issue (spam, harassment, misleading listing, safety concern, or other):");
    if (!reason?.trim()) return;
    const details = window.prompt("Additional details (optional):") || "";
    const { error } = await supabaseClient.from("reports").insert({
      reporter_id: currentUser.id, target_type: type, target_id: id, reason: reason.trim(), details: details.trim() || null
    });
    if (error) return showError(error);
    toast("Report saved for platform-admin review.");
  }

  async function handleSignIn(event) {
    event.preventDefault();
    const button = $("#emailSignIn");
    const email = $("#signInEmail").value.trim();
    setBusy(button, true, "Sending link…");
    const { error } = await supabaseClient.auth.signInWithOtp({
      email,
      options: { emailRedirectTo: window.location.origin + window.location.pathname }
    });
    setBusy(button, false);
    if (error) return showError(error);
    $("#authMessage").textContent = "Check your email for a secure sign-in link.";
  }

  function bindEvents() {
    $$(".nav-link").forEach(button => button.addEventListener("click", () => go(button.dataset.view)));
    $$("[data-go]").forEach(button => button.addEventListener("click", () => go(button.dataset.go)));
    $("#rideSearch").addEventListener("input", renderRides);
    $("#orderSearch").addEventListener("input", renderOrders);
    $("#rideForm").addEventListener("submit", createRide);
    $("#orderForm").addEventListener("submit", createOrder);
    $("#ratingForm").addEventListener("submit", submitRating);
    $("#appFeedbackForm").addEventListener("submit", submitAppFeedback);
    $("#chatForm").addEventListener("submit", sendChatMessage);
    $("#quickOffer").addEventListener("click", () => prepareRideEditor());
    $("#offerRideButton").addEventListener("click", () => prepareRideEditor());
    $("#createOrderButton").addEventListener("click", () => prepareOrderEditor());
    $$("[data-close]").forEach(button => button.addEventListener("click", () => {
      setModalOpen(button.dataset.close, false);
      if (button.dataset.close === "chatModal") chatTarget = null;
    }));
    $$(".modal-backdrop").forEach(modal => modal.addEventListener("click", event => {
      if (event.target === modal) {
        setModalOpen(modal, false);
        if (modal.id === "chatModal") chatTarget = null;
      }
    }));
    document.addEventListener("keydown", event => {
      if (event.key === "Escape") $$(".modal-backdrop.open").forEach(modal => {
        setModalOpen(modal, false);
        if (modal.id === "chatModal") chatTarget = null;
      });
    });

    $("#rideList").addEventListener("click", event => {
      const join = event.target.closest("[data-join-ride]");
      const cancel = event.target.closest("[data-cancel-ride]");
      const edit = event.target.closest("[data-edit-ride]");
      const report = event.target.closest("[data-report-type]");
      const block = event.target.closest("[data-block-user]");
      if (join) joinListing("ride", join.dataset.joinRide);
      else if (cancel) cancelListing("rides", cancel.dataset.cancelRide);
      else if (edit) prepareRideEditor(rides.find(item => item.id === edit.dataset.editRide));
      else if (report) submitReport(report.dataset.reportType, report.dataset.reportId);
      else if (block) blockUser(block.dataset.blockUser);
    });
    $("#orderList").addEventListener("click", event => {
      const join = event.target.closest("[data-join-order]");
      const close = event.target.closest("[data-close-order]");
      const edit = event.target.closest("[data-edit-order]");
      const report = event.target.closest("[data-report-type]");
      const block = event.target.closest("[data-block-user]");
      if (join) joinListing("order", join.dataset.joinOrder);
      else if (close) cancelListing("group_orders", close.dataset.closeOrder);
      else if (edit) prepareOrderEditor(orders.find(item => item.id === edit.dataset.editOrder));
      else if (report) submitReport(report.dataset.reportType, report.dataset.reportId);
      else if (block) blockUser(block.dataset.blockUser);
    });
    $("#activityList").addEventListener("click", event => {
      const button = event.target.closest("[data-leave-type]");
      if (button) withdrawParticipation(button.dataset.leaveType, button.dataset.leaveId);
    });
    $("#organizerRequests").addEventListener("click", event => {
      const button = event.target.closest("[data-request-action]");
      if (button) setParticipationStatus(button.dataset.requestType, button.dataset.requestId, button.dataset.requestAction);
    });
    $("#reviewPartners").addEventListener("click", event => {
      const confirm = event.target.closest("[data-confirm-partner]");
      const rate = event.target.closest("[data-rate-partner]");
      if (confirm) confirmSharedActivity(JSON.parse(confirm.dataset.confirmPartner));
      else if (rate) openRatingForm(JSON.parse(rate.dataset.ratePartner));
    });
    $("#activityChats").addEventListener("click", event => {
      const button = event.target.closest("[data-open-chat]");
      if (button) openActivityChat(JSON.parse(button.dataset.openChat));
    });
    $("#contactExchange").addEventListener("click", event => {
      const button = event.target.closest("[data-contact-action]");
      if (button) updateContactExchange(button.dataset.contactAction);
    });
    $("#reportChatPartner").addEventListener("click", () => {
      if (chatTarget) submitReport("user", chatTarget.other_user_id);
    });
    $("#blockChatPartner").addEventListener("click", async () => {
      if (!chatTarget) return;
      const partnerId = chatTarget.other_user_id;
      if (await blockUser(partnerId)) {
        setModalOpen("chatModal", false);
        chatTarget = null;
      }
    });
    $("#communitySelect").addEventListener("change", async event => {
      activeCommunity = memberships.find(item => item.community.id === event.target.value)?.community || null;
      updateCommunityPicker();
      await refreshCommunityData();
    });
    $("#joinCommunityButton").addEventListener("click", () => openCommunityModal(false));
    $("#createCommunityButton").addEventListener("click", () => openCommunityModal(true));
    $("#joinCommunityHeader").addEventListener("click", () => openCommunityModal(false));
    $("#createCommunityHeader").addEventListener("click", () => openCommunityModal(true));
    $("#communitySearch").addEventListener("input", loadCommunityDirectory);
    $("#communityForm").addEventListener("submit", createCommunity);
    $("#communityDirectory").addEventListener("click", event => {
      const button = event.target.closest("[data-join-community]");
      if (button) joinCommunity(button.dataset.joinCommunity);
    });
    $("#reviewCommunityRequests").addEventListener("click", reviewCommunityRequests);
    $("#signOutButton").addEventListener("click", async () => {
      const { error } = await supabaseClient.auth.signOut();
      if (error) showError(error);
    });
    $("#authFormEmail").addEventListener("submit", handleSignIn);
    $("#notificationButton").addEventListener("click", () => $("#notificationPanel").classList.toggle("open"));
    $("#closeNotifications").addEventListener("click", () => $("#notificationPanel").classList.remove("open"));
    $("#notificationList").addEventListener("click", async event => {
      const item = event.target.closest("[data-notification]");
      if (!item) return;
      const { error } = await supabaseClient.from("notifications").update({ read_at: new Date().toISOString() }).eq("id", item.dataset.notification).eq("user_id", currentUser.id);
      if (error) return showError(error);
      await loadNotifications();
    });
    $("#circleHerToggle").addEventListener("change", async event => {
      const enabled = event.target.checked;
      if (enabled && !window.confirm("Circle Her is an opt-in preference, not identity verification or a safety guarantee. Enable it for your account?")) {
        event.target.checked = false;
        return;
      }
      const { error } = await supabaseClient.from("profiles").update({ circle_her_opt_in: enabled }).eq("id", currentUser.id);
      if (error) {
        event.target.checked = !enabled;
        return showError(error);
      }
      profile.circle_her_opt_in = enabled;
      toast("Circle Her preference saved.");
    });
    $("#editProfileButton").addEventListener("click", editProfile);
    $("#editPrivateContactButton").addEventListener("click", editPrivateContact);
    $("#manageBlocksButton").addEventListener("click", manageBlocks);
  }

  async function openCommunityModal(createMode) {
    setModalOpen("communityModal", true);
    $("#createCommunityDetails").open = Boolean(createMode);
    await loadCommunityDirectory();
  }

  async function loadCommunityDirectory() {
    const search = $("#communitySearch").value.trim();
    let communitiesQuery = supabaseClient.from("communities")
      .select("id,name,community_type,description,join_mode")
      .neq("join_mode", "invite")
      .order("name");
    if (search) communitiesQuery = communitiesQuery.ilike("name", `%${search}%`);
    const [communityResult, membershipResult] = await Promise.all([
      communitiesQuery,
      supabaseClient.from("community_members").select("community_id,status").eq("user_id", currentUser.id)
    ]);
    if (communityResult.error) return showError(communityResult.error);
    if (membershipResult.error) return showError(membershipResult.error);
    const membershipsById = new Map((membershipResult.data || []).map(item => [item.community_id, item.status]));
    const directory = communityResult.data || [];
    $("#communityDirectory").innerHTML = directory.length ? directory.map(community => {
      const status = membershipsById.get(community.id);
      const button = status === "active"
        ? `<button class="join-button" disabled>Joined</button>`
        : status === "pending"
          ? `<button class="join-button" disabled>Request pending</button>`
          : `<button class="join-button" data-join-community="${community.id}">${community.join_mode === "open" ? "Join" : "Request to join"}</button>`;
      return `<article class="community-directory-card"><div class="community-avatar">${escapeHTML(community.name.slice(0,2).toUpperCase())}</div><div class="community-directory-copy"><strong>${escapeHTML(community.name)}</strong><small>${escapeHTML(community.community_type)} · ${community.join_mode === "open" ? "Open membership" : "Admin approval"}</small><p>${escapeHTML(community.description || "A community sharing rides and orders.")}</p></div>${button}</article>`;
    }).join("") : `<p class="empty-state">No matching communities. Create one below.</p>`;
  }

  async function joinCommunity(communityId) {
    const { data: community, error: communityError } = await supabaseClient.from("communities")
      .select("id,name,join_mode").eq("id", communityId).single();
    if (communityError) return showError(communityError);
    const { data: joinStatus, error: joinError } = await supabaseClient.rpc("join_community", { p_community_id: communityId });
    if (joinError) return showError(joinError);
    await loadMemberships();
    if (joinStatus === "active") {
      activeCommunity = memberships.find(item => item.community.id === communityId)?.community || activeCommunity;
    }
    updateCommunityPicker();
    if (activeCommunity) await refreshCommunityData();
    await loadCommunityDirectory();
    toast(joinStatus === "active" ? `You joined ${community.name}.` : `Your request to join ${community.name} was sent.`);
  }

  async function createCommunity(event) {
    event.preventDefault();
    const form = event.currentTarget;
    const values = Object.fromEntries(new FormData(form));
    const { data, error } = await supabaseClient.rpc("create_community", {
      p_name: values.name.trim(), p_description: values.description.trim() || null,
      p_community_type: values.type, p_join_mode: values.joinMode
    });
    if (error) return showError(error);
    await loadMemberships();
    activeCommunity = memberships.find(item => item.community.id === data)?.community || memberships[0]?.community || null;
    updateCommunityPicker();
    await refreshCommunityData();
    form.reset();
    setModalOpen("communityModal", false);
    toast("Community created. You are its admin.");
  }

  async function reviewCommunityRequests() {
    if (!activeCommunity) return;
    const { data, error } = await supabaseClient.rpc("list_community_requests", { p_community_id: activeCommunity.id });
    if (error) return showError(error);
    if (!data?.length) return toast("There are no pending requests.");
    const choices = data.map((item, index) => `${index + 1}. ${item.display_name} — ${new Date(item.requested_at).toLocaleDateString()}`).join("\n");
    const answer = window.prompt(`Pending membership requests:\n${choices}\n\nEnter a request number to review:`);
    const index = Number(answer) - 1;
    if (!Number.isInteger(index) || index < 0 || index >= data.length) return;
    const approved = window.confirm(`Approve ${data[index].display_name}'s request to join ${activeCommunity.name}?`);
    const { error: decisionError } = await supabaseClient.rpc("manage_community_request", {
      p_community_id: activeCommunity.id,
      p_user_id: data[index].membership_id,
      p_approve: approved
    });
    if (decisionError) return showError(decisionError);
    await loadNotifications();
    toast(approved ? "Membership approved." : "Membership request declined.");
  }

  async function editProfile() {
    const name = window.prompt("What name should community members see?", profile.display_name);
    if (!name?.trim()) return;
    const { data, error } = await supabaseClient.from("profiles").update({ display_name: name.trim() })
      .eq("id", currentUser.id).select("*").single();
    if (error) return showError(error);
    profile = data;
    updateProfileHeader();
    await refreshCommunityData();
    toast("Profile name updated.");
  }

  async function editPrivateContact() {
    const phone = window.prompt("Enter your phone number to store privately. Leave blank to remove it. It is shared only after both activity partners agree:", "");
    if (phone === null) return;
    const { error } = await supabaseClient.rpc("save_private_contact", { p_phone: phone.trim() });
    if (error) return showError(error);
    toast(phone.trim() ? "Your private contact number was saved." : "Your private contact number was removed.");
  }

  async function blockUser(userId) {
    if (!window.confirm("Block this member? You will no longer be able to message each other or join each other's activities.")) return false;
    const { error } = await supabaseClient.from("blocks").insert({ blocker_id: currentUser.id, blocked_id: userId });
    if (error) {
      showError(error);
      return false;
    }
    await refreshCommunityData();
    toast("Member blocked.");
    return true;
  }

  async function manageBlocks() {
    const { data, error } = await supabaseClient.from("blocks").select("blocked_id,created_at").eq("blocker_id", currentUser.id);
    if (error) return showError(error);
    if (!data?.length) return toast("You haven't blocked anyone.");
    const choices = data.map((item, index) => `${index + 1}. ${item.blocked_id}`).join("\n");
    const answer = window.prompt(`Blocked member IDs:\n${choices}\n\nEnter a number to unblock:`);
    const index = Number(answer) - 1;
    if (!Number.isInteger(index) || index < 0 || index >= data.length) return;
    const { error: unblockError } = await supabaseClient.from("blocks").delete()
      .eq("blocker_id", currentUser.id).eq("blocked_id", data[index].blocked_id);
    if (unblockError) return showError(unblockError);
    toast("Member unblocked.");
  }

  bindEvents();
  boot().catch(error => {
    console.error(error);
    showAuth(error.message || "Could not start Trust Circle.");
  });
})();
