const DEFAULT_SERVER = "";
const serverEl = document.getElementById("serverUrl");
const tokenEl = document.getElementById("token");
const syncBtn = document.getElementById("syncBtn");
const statusEl = document.getElementById("status");

chrome.storage.local.get(["serverUrl", "token", "lastStatus"]).then((data) => {
  serverEl.value = data.serverUrl || DEFAULT_SERVER;
  tokenEl.value = data.token || "";
  statusEl.textContent = data.lastStatus || "尚未同步";
});

syncBtn.addEventListener("click", async () => {
  syncBtn.disabled = true;
  statusEl.textContent = "正在同步...";
  await chrome.storage.local.set({
    serverUrl: serverEl.value.trim() || DEFAULT_SERVER,
    token: tokenEl.value.trim()
  });

  chrome.runtime.sendMessage({ type: "SYNC_NOW" }, (res) => {
    syncBtn.disabled = false;
    if (!res) {
      statusEl.textContent = "同步失败：后台无响应";
      return;
    }
    if (res.ok) {
      const r = res.result;
      statusEl.textContent = `同步完成！拉取 书签 ${r.pulledBookmarks} / 历史 ${r.pulledHistory}，上传 书签 ${r.pushedBookmarks} / 历史 ${r.pushedHistory}`;
    } else {
      statusEl.textContent = `同步失败：${res.error}`;
    }
  });
});
