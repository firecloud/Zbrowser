const DEFAULT_SERVER = "";
const SYNC_ALARM = "zbrowser-periodic-sync";

chrome.runtime.onInstalled.addListener(() => {
  chrome.alarms.create(SYNC_ALARM, { periodInMinutes: 15 });
});

chrome.runtime.onStartup.addListener(() => {
  chrome.alarms.create(SYNC_ALARM, { periodInMinutes: 15 });
  runSync().catch(() => {});
});

chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === SYNC_ALARM) {
    runSync().catch(() => {});
  }
});

chrome.bookmarks.onCreated.addListener(() => {
  runSync().catch(() => {});
});

chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
  if (msg && msg.type === "SYNC_NOW") {
    runSync()
      .then((result) => sendResponse({ ok: true, result }))
      .catch((err) => sendResponse({ ok: false, error: err.message }));
    return true;
  }
});

async function getConfig() {
  const data = await chrome.storage.local.get(["serverUrl", "token", "lastSync"]);
  return {
    serverUrl: (data.serverUrl || DEFAULT_SERVER).replace(/\/+$/, ""),
    token: (data.token || "").trim(),
    lastSync: Number(data.lastSync || 0)
  };
}

function flattenBookmarks(nodes, parentTitle = "", acc = []) {
  for (const node of nodes) {
    if (node.url && /^https?:\/\//i.test(node.url)) {
      acc.push({
        guid: `chrome_${node.id}`,
        parent_title: parentTitle,
        title: node.title || node.url,
        url: node.url,
        date_added: (node.dateAdded || Date.now()) / 1000,
        deleted: 0
      });
    }
    if (node.children) {
      flattenBookmarks(node.children, node.title || parentTitle, acc);
    }
  }
  return acc;
}

async function runSync() {
  const cfg = await getConfig();
  if (!cfg.serverUrl || !cfg.token) {
    throw new Error("请先填写同步服务器地址和 Sync Token");
  }

  const headers = {
    Authorization: `Bearer ${cfg.token}`,
    "Content-Type": "application/json"
  };

  // 1. Pull delta from ZBrowser Sync server
  const pullRes = await fetch(`${cfg.serverUrl}/api/v1/sync?since=${cfg.lastSync}`, {
    method: "GET",
    headers
  });
  if (!pullRes.ok) {
    throw new Error(`拉取失败 HTTP ${pullRes.status}`);
  }
  const pullData = await pullRes.json();

  // Merge remote bookmarks into Chrome (avoid duplicates by URL)
  const tree = await chrome.bookmarks.getTree();
  const existingBookmarks = flattenBookmarks(tree);
  const existingUrlSet = new Set(existingBookmarks.map((b) => b.url));

  let pulledBookmarks = 0;
  for (const item of pullData.bookmarks || []) {
    if (item.deleted || !item.url || existingUrlSet.has(item.url)) continue;
    try {
      await chrome.bookmarks.create({
        title: item.title || item.url,
        url: item.url
      });
      existingUrlSet.add(item.url);
      pulledBookmarks++;
    } catch (_) {}
  }

  // Merge remote history into Chrome
  let pulledHistory = 0;
  for (const item of pullData.history || []) {
    if (!item.url || !/^https?:\/\//i.test(item.url)) continue;
    try {
      await chrome.history.addUrl({ url: item.url });
      pulledHistory++;
    } catch (_) {}
  }

  // 2. Push Chrome bookmarks & last 30 days of history
  const thirtyDaysAgo = Date.now() - 30 * 24 * 3600 * 1000;
  const historyItems = await chrome.history.search({
    text: "",
    startTime: thirtyDaysAgo,
    maxResults: 2000
  });

  const historyPayload = historyItems
    .filter((h) => h.url && /^https?:\/\//i.test(h.url))
    .map((h) => ({
      url: h.url,
      title: h.title || "",
      visit_time: (h.lastVisitTime || Date.now()) / 1000,
      visit_count: h.visitCount || 1
    }));

  const pushRes = await fetch(`${cfg.serverUrl}/api/v1/sync`, {
    method: "POST",
    headers,
    body: JSON.stringify({
      bookmarks: existingBookmarks,
      history: historyPayload
    })
  });
  if (!pushRes.ok) {
    throw new Error(`上传失败 HTTP ${pushRes.status}`);
  }
  const pushData = await pushRes.json();

  const nextSync = Math.max(pullData.server_time || 0, pushData.server_time || 0);
  await chrome.storage.local.set({
    lastSync: nextSync,
    lastStatus: `成功 (${new Date().toLocaleTimeString()}): 拉取 书签${pulledBookmarks}/历史${pulledHistory}, 上传 书签${pushData.upserted_bookmarks}/历史${pushData.upserted_history}`
  });

  return {
    pulledBookmarks,
    pulledHistory,
    pushedBookmarks: pushData.upserted_bookmarks,
    pushedHistory: pushData.upserted_history
  };
}
