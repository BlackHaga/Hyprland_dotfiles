pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs
import qs.services
import "../lib/FileUtils.js" as FileUtils

Singleton {
    id: root

    readonly property string providerId: "bing"
    readonly property string displayName: "Bing"
    readonly property bool requiresApiKey: false

    property string query: ""
    readonly property bool isLoading: fetchProcess.running || historyProcess.running
    readonly property bool isApplying: downloadSetProcess.running || downloadSaveProcess.running
    readonly property bool isSaving: downloadSaveProcess.running
    readonly property bool thumbBusy: thumbProcess.running
    readonly property int maxAutoRetries: 2
    property int failedCount: 0

    ListModel {
        id: wallpaperModel
    }

    property alias items: wallpaperModel
    readonly property int itemCount: wallpaperModel.count

    property var _allItems: []
    property var _retryQueue: []
    property var _cached: ({})
    property bool _historyLoaded: false
    property bool _pendingFetch: false
    property string _activeDownloadId: ""
    property string _activeSaveId: ""
    property int _setPopupUid: -1
    property int _savePopupUid: -1
    property string _setDest: ""
    property string _saveDest: ""

    property string _lastAppliedDate: ""
    property bool _dailyPendingForce: false
    property string _dailyStatus: ""
    property string _dailyDate: ""
    property string _dailyPath: ""

    // Provider contract
    function activate() {
        root.loadCached();
    }

    function deactivate() {
    }

    function setQuery(q) {
        if (root.query !== q) {
            root.query = q;
            root.applyFilter();
            return true;
        }
        return false;
    }

    function retryItem(id) {
        retryThumb(id);
    }

    function primaryAction(wp) {
        if (wp && !wp.isPlaceholder && wp.state === "ready")
            downloadAndSet(wp);
    }

    function secondaryAction(wp) {
        if (wp && !wp.isPlaceholder && wp.state === "ready")
            downloadAndSave(wp);
    }

    // History and filtering
    function entryFromMeta(raw) {
        const thumb = raw.local_thumb || "";
        return {
            id: raw.id || raw.date || "",
            date: raw.date || raw.id || "",
            title: raw.title || raw.date || "",
            headline: raw.headline || "",
            credit: raw.credit || "",
            image: raw.image || "",
            thumbUrl: raw.thumb_url || "",
            thumb: thumb,
            state: thumb !== "" ? "ready" : "loading",
            thumbAttempts: 0
        };
    }

    function formatDisplayDate(value) {
        const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value || "");
        if (!match)
            return value || "";
        return `${match[3]}/${match[2]}/${match[1]}`;
    }

    function itemForModel(entry) {
        return {
            id: entry.id,
            date: entry.date,
            title: entry.title,
            headline: entry.headline,
            credit: entry.credit,
            image: entry.image,
            path: entry.image,
            url: "",
            thumb: entry.thumb,
            thumbUrl: entry.thumbUrl,
            badge: root.formatDisplayDate(entry.date),
            state: entry.state,
            animated: false,
            thumbAttempts: entry.thumbAttempts,
            isPlaceholder: false
        };
    }

    function filteredEntries() {
        const tokens = root.query.trim().toLowerCase().split(/\s+/).filter(Boolean);
        if (tokens.length === 0)
            return root._allItems;
        return root._allItems.filter(entry => {
            const hay = `${entry.title || ""} ${entry.headline || ""} ${entry.date || ""} ${root.formatDisplayDate(entry.date)}`.toLowerCase();
            return tokens.every(token => hay.includes(token));
        });
    }

    function rowsEqual(a, b) {
        if (!a || !b)
            return false;
        return a.id === b.id
            && a.date === b.date
            && a.title === b.title
            && a.headline === b.headline
            && a.credit === b.credit
            && a.image === b.image
            && a.path === b.path
            && a.url === b.url
            && a.thumb === b.thumb
            && a.thumbUrl === b.thumbUrl
            && a.badge === b.badge
            && a.state === b.state
            && a.thumbAttempts === b.thumbAttempts
            && a.isPlaceholder === b.isPlaceholder;
    }

    function reconcileModel(entries) {
        let index = 0;
        while (index < entries.length) {
            const next = root.itemForModel(entries[index]);
            const current = index < wallpaperModel.count ? wallpaperModel.get(index) : null;
            if (current && current.id === next.id) {
                if (!root.rowsEqual(current, next))
                    wallpaperModel.set(index, next);
                index++;
                continue;
            }

            let found = -1;
            for (let j = index + 1; j < wallpaperModel.count; j++) {
                if (wallpaperModel.get(j).id === next.id) {
                    found = j;
                    break;
                }
            }

            if (found !== -1) {
                wallpaperModel.move(found, index, 1);
                if (!root.rowsEqual(wallpaperModel.get(index), next))
                    wallpaperModel.set(index, next);
            } else {
                wallpaperModel.insert(index, next);
            }
            index++;
        }
        while (wallpaperModel.count > entries.length)
            wallpaperModel.remove(wallpaperModel.count - 1);
    }

    function applyFilter() {
        root.reconcileModel(root.filteredEntries());
        root.updateFailedCount();
    }

    function handleMeta(jsonText) {
        let data;
        try {
            data = JSON.parse(jsonText);
        } catch (e) {
            console.warn("[Bing] invalid metadata payload");
            return;
        }
        if (data && data.error)
            console.warn("[Bing] sync:", data.error);
        if (!data || !Array.isArray(data.items)) {
            if (!data || !data.error) {
                root._allItems = [];
                root.applyFilter();
            }
            return;
        }
        root._historyLoaded = true;
        root._cached = {};
        for (const raw of data.items) {
            const rawId = raw.id || raw.date || "";
            if (rawId !== "")
                root._cached[rawId] = raw.downloaded ? raw.local_download : "";
        }
        root._allItems = data.items.map(entry => root.entryFromMeta(entry)).filter(entry => entry.id !== "");
        root.applyFilter();
    }

    function indexOfId(id) {
        for (let i = 0; i < wallpaperModel.count; i++) {
            if (wallpaperModel.get(i).id === id)
                return i;
        }
        return -1;
    }

    function refreshModelRow(id) {
        const index = root.indexOfId(id);
        if (index === -1)
            return;
        const entry = root._allItems.find(item => item.id === id);
        if (!entry)
            return;
        const next = root.itemForModel(entry);
        if (!root.rowsEqual(wallpaperModel.get(index), next))
            wallpaperModel.set(index, next);
    }

    function updateFailedCount() {
        let count = 0;
        for (let i = 0; i < root._allItems.length; i++) {
            if (root._allItems[i].state === "failed")
                count++;
        }
        root.failedCount = count;
    }

    function handleThumb(id, ok, path) {
        const entry = root._allItems.find(item => item.id === id);
        if (!entry)
            return;
        if (ok) {
            entry.thumb = path;
            entry.state = "ready";
        } else {
            entry.thumb = "";
            entry.state = "failed";
        }
        root.refreshModelRow(id);
        root.updateFailedCount();
    }

    function handleLine(line) {
        if (line.startsWith("META "))
            root.handleMeta(line.substring(5));
        else if (line.startsWith("THUMB ")) {
            const parts = line.split(" ");
            root.handleThumb(parts[1], parts[2] === "ok", parts.slice(3).join(" "));
        }
    }

    function loadCached() {
        if (root._historyLoaded || historyProcess.running)
            return;
        historyProcess.exec([Paths.wallpaperFetcherScript, "bing", "history"]);
    }

    function fetch() {
        if (fetchProcess.running)
            return;
        if (historyProcess.running) {
            root._pendingFetch = true;
            return;
        }
        fetchProcess.exec([Paths.wallpaperFetcherScript, "bing", "fetch"]);
    }

    function queueThumbRetry(id, url) {
        for (let i = 0; i < root._retryQueue.length; i++) {
            if (root._retryQueue[i].id === id)
                return;
        }
        root._retryQueue.push({
            id: id,
            url: url
        });
    }

    function isRetryQueued(id) {
        for (let i = 0; i < root._retryQueue.length; i++) {
            if (root._retryQueue[i].id === id)
                return true;
        }
        return false;
    }

    function retryThumb(id) {
        const entry = root._allItems.find(item => item.id === id);
        if (!entry) {
            console.warn("[Bing] retryThumb: id not in model:", id);
            return;
        }
        if (entry.state === "ready") {
            console.warn("[Bing] retryThumb: already ready:", id);
            return;
        }
        if (!entry.thumbUrl) {
            console.warn("[Bing] retryThumb: no thumb URL, refetching:", id);
            root.fetch();
            return;
        }
        entry.thumbAttempts = (entry.thumbAttempts || 0) + 1;
        entry.state = "loading";
        root.refreshModelRow(id);
        root.updateFailedCount();
        root.queueThumbRetry(id, entry.thumbUrl);
        root.flushRetryQueue();
    }

    function retryAllFailed() {
        for (let i = 0; i < root._allItems.length; i++) {
            const entry = root._allItems[i];
            if (entry.state !== "failed" || !entry.thumbUrl)
                continue;
            entry.state = "loading";
            root.refreshModelRow(entry.id);
            root.queueThumbRetry(entry.id, entry.thumbUrl);
        }
        root.updateFailedCount();
        root.flushRetryQueue();
    }

    function requestAutoRetry(id) {
        const entry = root._allItems.find(item => item.id === id);
        if (!entry || entry.state !== "failed" || !entry.thumbUrl)
            return;
        if ((entry.thumbAttempts || 0) >= root.maxAutoRetries)
            return;
        root.retryThumb(id);
    }

    function sweepLoadingEntries() {
        let dirty = false;
        for (let i = 0; i < root._allItems.length; i++) {
            const entry = root._allItems[i];
            if (entry.state === "loading" && !root.isRetryQueued(entry.id)) {
                entry.state = "failed";
                root.refreshModelRow(entry.id);
                dirty = true;
            }
        }
        if (dirty)
            root.updateFailedCount();
    }

    function flushRetryQueue() {
        if (root._retryQueue.length === 0 || thumbProcess.running)
            return;
        const batch = root._retryQueue.splice(0, root._retryQueue.length);
        thumbProcess.exec([Paths.wallpaperFetcherScript, "bing", "thumbs", "--items", JSON.stringify(batch)]);
    }

    // Set / Save
    function downloadAndSet(wp) {
        if (downloadSetProcess.running || downloadSaveProcess.running) {
            GlobalIpc.popup.showInfo("Still applying the previous wallpaper...", "", 3000);
            return false;
        }
        if (!wp || wp.id === root._activeDownloadId)
            return false;
        const cached = root._cached[wp.id];
        if (cached) {
            GlobalIpc.popup?.completeProgress(-1, true, "Wallpaper Applied", "", 5000);
            Quickshell.execDetached(["sh", "-c", `$BN_SCRIPTS/select-wallpaper --path ${cached}`]);
            DesktopService.selectWallpaper(cached);
            return true;
        }
        root._activeDownloadId = wp.id;
        root._setDest = "";
        root._setPopupUid = GlobalIpc.popup?.showProgress("Applying Wallpaper", wp.title ?? "") ?? -1;
        downloadSetProcess.exec([Paths.wallpaperFetcherScript, "bing", "download", "--url", wp.path, "--id", wp.id]);
        return true;
    }

    function downloadAndSave(wp) {
        if (downloadSetProcess.running || downloadSaveProcess.running) {
            GlobalIpc.popup.showInfo("Still saving the previous wallpaper...", "", 3000);
            return false;
        }
        if (!wp || wp.id === root._activeSaveId)
            return false;
        root._activeSaveId = wp.id;
        root._saveDest = "";
        root._savePopupUid = GlobalIpc.popup?.showProgress("Saving Wallpaper", wp.title ?? "") ?? -1;
        downloadSaveProcess.exec([Paths.wallpaperFetcherScript, "bing", "download", "--url", wp.path, "--id", wp.id, "--save"]);
        return true;
    }

    function handleDownloadSetLine(line) {
        if (line.startsWith("PROGRESS ")) {
            const v = parseFloat(line.substring(9));
            if (!isNaN(v) && root._setPopupUid !== -1)
                GlobalIpc.popup?.setProgress(root._setPopupUid, v);
        } else if (line !== "") {
            root._setDest = line;
        }
    }

    function handleDownloadSaveLine(line) {
        if (line.startsWith("PROGRESS ")) {
            const v = parseFloat(line.substring(9));
            if (!isNaN(v) && root._savePopupUid !== -1)
                GlobalIpc.popup?.setProgress(root._savePopupUid, v);
        } else if (line !== "") {
            root._saveDest = line;
        }
    }

    function finishDownloadSet() {
        const dest = root._setDest;
        const uid = root._setPopupUid;
        const id = root._activeDownloadId;
        root._setDest = "";
        root._setPopupUid = -1;
        root._activeDownloadId = "";
        if (dest) {
            root._cached[id] = dest;
            GlobalIpc.popup?.completeProgress(uid, true, "Wallpaper Applied", "", 5000);
            Quickshell.execDetached(["sh", "-c", `$BN_SCRIPTS/select-wallpaper --path ${dest}`]);
            DesktopService.selectWallpaper(dest);
        } else {
            GlobalIpc.popup?.completeProgress(uid, false, "Apply Failed", "", 5000);
        }
    }

    function finishDownloadSave() {
        const dest = root._saveDest;
        const uid = root._savePopupUid;
        root._saveDest = "";
        root._savePopupUid = -1;
        root._activeSaveId = "";
        if (dest) {
            GlobalIpc.popup?.completeProgress(uid, true, "Wallpaper Saved", "", 5000);
            Quickshell.execDetached(["sh", "-c", "$BN_SCRIPTS/wallwatch --refresh"]);
        } else {
            GlobalIpc.popup?.completeProgress(uid, false, "Download Failed", "", 5000);
        }
    }

    // Daily auto-apply
    function localDateString() {
        const d = new Date();
        const month = String(d.getMonth() + 1).padStart(2, "0");
        const day = String(d.getDate()).padStart(2, "0");
        return `${d.getFullYear()}-${month}-${day}`;
    }

    function msUntilNextMidnight() {
        const now = new Date();
        const next = new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1, 0, 0, 0, 0);
        return Math.max(1000, next.getTime() - now.getTime() + 500);
    }

    function scheduleMidnight() {
        if (!GlobalSettings.bingDailyEnabled)
            return;
        dailyTimer.stop();
        dailyTimer.interval = root.msUntilNextMidnight();
        dailyTimer.start();
    }

    function scheduleRetry() {
        if (!GlobalSettings.bingDailyEnabled)
            return;
        dailyTimer.stop();
        dailyTimer.interval = 4 * 60 * 60 * 1000;
        dailyTimer.start();
    }

    function armNext(date) {
        if (date === root.localDateString())
            root.scheduleMidnight();
        else
            root.scheduleRetry();
    }

    function loadState() {
        try {
            const data = JSON.parse(stateFile.text() || "{}");
            if (data && typeof data.lastAppliedDate === "string")
                root._lastAppliedDate = data.lastAppliedDate;
        } catch (e) {}
    }

    function saveState() {
        stateFile.setData(JSON.stringify({
            lastAppliedDate: root._lastAppliedDate
        }));
    }

    function handleDailyLine(line) {
        if (!line.startsWith("DAILY "))
            return;
        const parts = line.split(" ");
        root._dailyStatus = parts[1] || "";
        root._dailyDate = parts[2] || "";
        root._dailyPath = parts.slice(3).join(" ");
    }

    function runDailyCheck(force = false) {
        if (!GlobalSettings.bingDailyEnabled)
            return;
        if (dailyProcess.running) {
            if (force)
                root._dailyPendingForce = true;
            return;
        }
        dailyTimer.stop();
        root._dailyStatus = "";
        root._dailyDate = "";
        root._dailyPath = "";
        root._dailyPendingForce = false;
        const args = [Paths.wallpaperFetcherScript, "bing", "daily", "--applied", root._lastAppliedDate || ""];
        if (force)
            args.push("--force");
        dailyProcess.exec(args);
    }

    function finishDaily(exitCode) {
        const status = root._dailyStatus;
        const date = root._dailyDate;
        const path = root._dailyPath;
        root._dailyStatus = "";
        root._dailyDate = "";
        root._dailyPath = "";

        if (!GlobalSettings.bingDailyEnabled) {
            root._dailyPendingForce = false;
            return;
        }

        // Pick up synced archive changes on the next local history load.
        root._historyLoaded = false;

        if (exitCode === 0 && status === "ok" && date !== "" && path !== "") {
            Quickshell.execDetached(["sh", "-c", `$BN_SCRIPTS/select-wallpaper --path ${path}`]);
            DesktopService.selectWallpaper(path);
            root._lastAppliedDate = date;
            root.saveState();
            root.armNext(date);
        } else if (exitCode === 0 && status === "same" && date !== "") {
            root.armNext(date);
        } else {
            root.scheduleRetry();
        }

        if (root._dailyPendingForce) {
            root._dailyPendingForce = false;
            root.runDailyCheck(true);
        }
    }

    function handleDailySettingChanged() {
        if (GlobalSettings.bingDailyEnabled) {
            startupCatchUp.stop();
            root.runDailyCheck(true);
        } else {
            dailyTimer.stop();
            root._dailyPendingForce = false;
            if (dailyProcess.running)
                dailyProcess.running = false;
        }
    }

    Component.onCompleted: {
        root.loadState();
        if (GlobalSettings.bingDailyEnabled)
            startupCatchUp.restart();
    }

    Connections {
        target: GlobalSettings

        function onBingDailyEnabledChanged() {
            root.handleDailySettingChanged();
        }
    }

    Timer {
        id: startupCatchUp
        interval: 1500
        repeat: false
        onTriggered: {
            if (GlobalSettings.bingDailyEnabled)
                root.runDailyCheck(false);
        }
    }

    Timer {
        id: dailyTimer
        repeat: false
        onTriggered: root.runDailyCheck(false)
    }

    FileView {
        id: stateFile
        path: FileUtils.trimFileProtocol(Paths.bingStateFile)
        blockLoading: true
        printErrors: false
    }

    Process {
        id: historyProcess
        stdout: SplitParser {
            onRead: data => root.handleLine(data.trim())
        }
        onRunningChanged: {
            if (!running) {
                root.sweepLoadingEntries();
                if (root._pendingFetch) {
                    root._pendingFetch = false;
                    root.fetch();
                }
            }
        }
    }

    Process {
        id: fetchProcess
        stdout: SplitParser {
            onRead: data => root.handleLine(data.trim())
        }
        onRunningChanged: {
            if (!running)
                root.sweepLoadingEntries();
        }
    }

    Process {
        id: thumbProcess
        stdout: SplitParser {
            onRead: data => root.handleLine(data.trim())
        }
        onRunningChanged: {
            if (!running) {
                root.sweepLoadingEntries();
                root.flushRetryQueue();
            }
        }
    }

    Process {
        id: downloadSetProcess
        stdout: SplitParser {
            onRead: data => root.handleDownloadSetLine(data.trim())
        }
        onRunningChanged: {
            if (!running)
                root.finishDownloadSet();
        }
    }

    Process {
        id: downloadSaveProcess
        stdout: SplitParser {
            onRead: data => root.handleDownloadSaveLine(data.trim())
        }
        onRunningChanged: {
            if (!running)
                root.finishDownloadSave();
        }
    }

    Process {
        id: dailyProcess
        stdout: SplitParser {
            onRead: data => root.handleDailyLine(data.trim())
        }
        onExited: (exitCode, exitStatus) => root.finishDaily(exitCode)
    }
}
