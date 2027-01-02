// Angel app — Qt Quick face. GPL-3.0-or-later.
// Native shell; Muse pages open in the maintainer's browser. No Feed.
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window
import QtQuick.Dialogs

ApplicationWindow {
    id: win
    width: 1240; height: 820
    minimumWidth: 860; minimumHeight: 560
    visible: true
    title: "Angel"
    // Native frame (Wayland-safe); Bright & Cool interior.
    property var st: ({ chats: [], currentChat: "", goals: [], ideas: [],
        spaces: [], settings: { theme: "bright", fontSize: 14, browser: "default",
        browserCommand: "", jiggleOnApproval: true, badgeOnApproval: true,
        notifications: true, clubhouseUrl: "", clubhouseRoom: "general",
        agentName: "Angel", agentVibe: "", proactivity: "balanced",
        language: "en", autostart: false, reposPath: "" } })
    property string pane: "chat"
    property string toastText: ""
    property var approvals: []
    property var connectors: []
    property var repos: []
    property var library: []
    property string clubhouseStatus: "Not configured — set URL + token in Settings > Connection."
    property var clubhouseRooms: []
    property var clubhouseMsgs: []
    property var inbox: []
    property bool postInFlight: false
    property bool typing: false
    property string searchText: ""

    readonly property bool dark: st.settings.theme !== "light"
    readonly property color bg: dark ? "#14102a" : "#f4f6ff"
    readonly property color panel: dark ? "#1d1838" : "#ffffff"
    readonly property color panel2: dark ? "#262052" : "#e8ecff"
    readonly property color ink: dark ? "#f2f0ff" : "#191238"
    readonly property color muted: dark ? "#b9b3e6" : "#55507e"
    readonly property color blue: "#0339F8"
    readonly property color indigo: "#3C40C6"
    readonly property color violet: "#8F00FF"
    readonly property color turq: "#40E0D0"
    readonly property color pink: "#ff8fb8"
    readonly property int fs: st.settings.fontSize || 14

    // UI link (QML-callable): persists the current state.
    function save() { backend.saveStateJson(JSON.stringify(st)) }
    // UI link (QML-callable): loads the persisted state, falling back to defaults.
    function load() {
        try {
            var d = JSON.parse(backend.loadStateJson())
            if (d && d.chats) {
                for (var k in d.settings) st.settings[k] = d.settings[k]
                st.chats = d.chats; st.currentChat = d.currentChat || ""
                st.goals = d.goals || []; st.ideas = d.ideas || []
                st.spaces = d.spaces || []
            }
        } catch (e) {}
        if (st.chats.length === 0) newChat("Main chat", "main")
        refreshApprovals()
    }
    // UI link (QML-callable): uI: shows a transient status message.
    function toast(m) { toastText = m; toastTimer.restart() }
    // UI link (QML-callable): creates the chat.
    function newChat(title, kind) {
        var c = { id: backend.newId("chat"), title: title || "New chat",
                  kind: kind || "side", messages: [], updated: backend.nowMs() }
        st.chats.unshift(c); st.currentChat = c.id; pane = "chat"; save()
        return c
    }
    // UI link (QML-callable): returns the currently selected item.
    function current() {
        for (var i = 0; i < st.chats.length; i++)
            if (st.chats[i].id === st.currentChat) return st.chats[i]
        return st.chats[0]
    }
    // UI link (QML-callable): refreshes the approvals.
    function refreshApprovals() {
        approvals = JSON.parse(backend.approvalsJson())
    }
    // UI link (QML-callable): refreshes the connectors.
    function refreshConnectors() {
        connectors = JSON.parse(backend.connectorsJson())
        repos = JSON.parse(backend.reposJson())
        library = JSON.parse(backend.libraryJson())
    }
    // UI link (QML-callable): opens the entry.
    function openEntry(entry) {
        var cfg = (st.settings.pageUrls && st.settings.pageUrls[entry]) || ""
        toast(backend.openPage(entry, cfg))
    }
    // UI link: initial load from the C++ backend once the window exists.
    Component.onCompleted: load()
    // UI link: window focus is reported to the backend for badge/jiggle decisions.
    onActiveChanged: backend.windowActive = active
    // UI link: backend signals (approvals, toasts, clubhouse results) drive this UI.
    Connections {
        target: backend
        // UI link (QML-callable): handles the approvals changed event.
        function onApprovalsChanged() { win.refreshApprovals() }
        // UI link (QML-callable): handles the toast event.
        function onToast(m) { win.toast(m) }
        // UI link (QML-callable): handles the clubhouse result event.
        function onClubhouseResult(tag, ok, msg, payload) {
            win.clubhouseStatus = msg
            if (tag === "post") {
                win.postInFlight = false
                if (ok && win.st.outbox && win.st.outbox.length > 0) {
                    win.st.outbox.shift()
                    win.st.outbox = win.st.outbox.slice()
                    win.save()
                }
                win.flushOutbox()
            }
            if (!ok) return
            try {
                var d = JSON.parse(payload)
                if (tag === "rooms" || tag === "test")
                    win.clubhouseRooms = d.rooms || d || []
                if (tag === "messages")
                    win.clubhouseMsgs = d.messages || d || []
                if (tag === "post") win.loadClubhouse()
            } catch (e) {}
        }
    }
    // UI link (QML-callable): loads the clubhouse.
    function loadClubhouse() {
        var url = st.settings.clubhouseUrl, tok = backend.loadClubhouseToken()
        if (!url) { clubhouseStatus = "Not configured — Settings > Connection."; return }
        backend.clubhouseRooms(url, tok)
        backend.clubhouseMessages(url, tok, st.settings.clubhouseRoom || "general")
    }
    // UI link (QML-callable): flushes the outbox.
    function flushOutbox() {
        if (postInFlight || !st.outbox || st.outbox.length === 0) return
        if (!st.settings.clubhouseUrl) return
        postInFlight = true
        backend.clubhousePost(st.settings.clubhouseUrl,
            backend.loadClubhouseToken(),
            st.settings.clubhouseRoom || "general", st.outbox[0].text)
    }
    // UI link (QML-callable): queues the clubhouse.
    function queueClubhouse(text) {
        if (!st.outbox) st.outbox = []
        st.outbox.push({ text: text, queuedMs: backend.nowMs() })
        st.outbox = st.outbox.slice(); save(); flushOutbox()
    }
    // UI link (QML-callable): attaches the path.
    function attachPath(path) {
        var r = JSON.parse(backend.attachFile(path))
        if (!r.ok) { toast("Attach failed: " + r.error); return }
        var msg = "📎 File for Angel: " + r.name + " (" + r.size
            + " bytes, sha256 " + r.sha256 + ") in ~/AngelExchange/outbox/"
        var c = current()
        c.messages.push({ role: "user", text: msg, stamp: backend.nowStamp(),
                          file: r.name, sha: r.sha256 })
        st.chats = st.chats.slice(); save()
        if (st.settings.clubhouseUrl) queueClubhouse(msg)
        toast("File in outbox: " + r.name)
    }
    Timer {
        interval: 15000; repeat: true; running: true
        onTriggered: {
            if (win.st.settings.clubhouseUrl) {
                win.loadClubhouse(); win.flushOutbox()
            }
            win.inbox = JSON.parse(backend.inboxJson())
        }
    }
    Timer { id: toastTimer; interval: 3600; onTriggered: win.toastText = "" }

    background: Rectangle { color: win.bg }

    RowLayout {
        anchors.fill: parent; spacing: 0

        // ---------- sidebar: same options as the web app ----------
        Rectangle {
            Layout.preferredWidth: 264; Layout.fillHeight: true
            color: win.panel
            ColumnLayout {
                anchors.fill: parent; anchors.margins: 10; spacing: 4
                RowLayout {
                    Rectangle {
                        width: 40; height: 40; radius: 20
                        gradient: Gradient {
                            GradientStop { position: 0; color: win.blue }
                            GradientStop { position: 0.55; color: win.violet }
                            GradientStop { position: 1; color: win.pink }
                        }
                        Text { anchors.centerIn: parent; text: "♥"
                               color: "white"; font.pixelSize: 20 }
                    }
                    ColumnLayout {
                        spacing: 0
                        Text { text: win.st.settings.agentName || "Angel"
                               color: win.ink; font.pixelSize: 18; font.bold: true }
                        Text { text: win.st.settings.clubhouseUrl
                                   ? "local + clubhouse" : "local only"
                               color: win.muted; font.pixelSize: 11 }
                    }
                }
                TextField {
                    Layout.fillWidth: true
                    placeholderText: "Search chats and pages…  (Ctrl+K)"
                    color: win.ink
                    onTextChanged: win.searchText = text
                }
                Button {
                    Layout.fillWidth: true; text: "+  New chat"
                    onClicked: win.newChat("New chat", "side")
                }
                // Native panes
                Repeater {
                    model: [
                        { id: "chat", label: "Chat" },
                        { id: "approvals", label: "Approvals" },
                        { id: "connectors", label: "Connectors" },
                        { id: "clubhouse", label: "Clubhouse" },
                        { id: "local", label: "Goals · Ideas · Library" },
                        { id: "settings", label: "Settings" }
                    ]
                    Button {
                        Layout.fillWidth: true
                        text: modelData.label
                            + (modelData.id === "approvals" && backend.pendingApprovals > 0
                               ? "  (" + backend.pendingApprovals + ")" : "")
                        highlighted: win.pane === modelData.id
                        onClicked: {
                            win.pane = modelData.id
                            if (modelData.id === "connectors") win.refreshConnectors()
                            if (modelData.id === "clubhouse") win.loadClubhouse()
                            if (modelData.id === "approvals") win.refreshApprovals()
                        }
                    }
                }
                Text { text: "PAGES — OPEN IN YOUR BROWSER"; color: win.muted
                       font.pixelSize: 10; font.bold: true }
                // Web pages: real pages, opened in the maintainer's browser.
                // No Feed entry — the maintainer doesn't need feeds.
                Repeater {
                    model: [
                        { id: "chat", label: "Muse home / main chat" },
                        { id: "spaces", label: "Spaces" },
                        { id: "goals", label: "Goals" },
                        { id: "ideas", label: "Ideas" },
                        { id: "library", label: "Library" },
                        { id: "connections", label: "Connections / people" },
                        { id: "activity", label: "Activity" },
                        { id: "identity", label: "Identity" },
                        { id: "subscription", label: "Subscription" }
                    ]
                    Button {
                        Layout.fillWidth: true
                        visible: win.searchText === ""
                            || modelData.label.toLowerCase().indexOf(win.searchText.toLowerCase()) >= 0
                        text: "↗  " + modelData.label
                        onClicked: win.openEntry(modelData.id)
                    }
                }
                Text { text: "CHATS"; color: win.muted
                       font.pixelSize: 10; font.bold: true }
                ListView {
                    Layout.fillWidth: true; Layout.fillHeight: true
                    clip: true
                    model: win.st.chats.filter(function(c) {
                        return win.searchText === ""
                            || c.title.toLowerCase().indexOf(win.searchText.toLowerCase()) >= 0
                    })
                    delegate: Button {
                        width: ListView.view.width
                        text: (modelData.kind === "main" ? "★ " : "") + modelData.title
                        highlighted: modelData.id === win.st.currentChat
                        onClicked: { win.st.currentChat = modelData.id
                                     win.pane = "chat"; win.save() }
                        onPressAndHold: chatMenu.open()
                        Menu {
                            id: chatMenu
                            MenuItem { text: "Rename"
                                onTriggered: { renameField.text = modelData.title
                                               renameDialog.chatId = modelData.id
                                               renameDialog.open() } }
                            MenuItem { text: "Delete"
                                onTriggered: {
                                    win.st.chats = win.st.chats.filter(
                                        function(c) { return c.id !== modelData.id })
                                    if (win.st.chats.length === 0) win.newChat("Main chat", "main")
                                    win.st.currentChat = win.st.chats[0].id
                                    win.save()
                                } }
                        }
                    }
                }
                Text { text: "Local chats stay on this box. Pages open\nthe real muse.ai in your browser."
                       color: win.muted; font.pixelSize: 10; wrapMode: Text.Wrap }
            }
        }

        // ---------- main pane ----------
        ColumnLayout {
            Layout.fillWidth: true; Layout.fillHeight: true; spacing: 0

            // Chat pane
            ColumnLayout {
                visible: win.pane === "chat"
                Layout.fillWidth: true; Layout.fillHeight: true
                Text {
                    Layout.margins: 12
                    text: win.current() ? win.current().title : ""
                    color: win.ink; font.pixelSize: 17; font.bold: true
                }
                Text {
                    Layout.leftMargin: 12
                    text: win.st.settings.clubhouseUrl
                        ? "Local chat. Clubhouse posting lives in the Clubhouse pane; Muse itself is the ↗ pages."
                        : "Local-only chat — not connected to Muse. Use the ↗ pages for the real Angel, or set up Clubhouse in Settings."
                    color: win.muted; font.pixelSize: 11; wrapMode: Text.Wrap
                    Layout.fillWidth: true
                }
                ListView {
                    id: msgList
                    Layout.fillWidth: true; Layout.fillHeight: true
                    Layout.margins: 12; clip: true; spacing: 8
                    model: win.current() ? win.current().messages : []
                    delegate: Rectangle {
                        property int msgIndex: index
                        width: msgList.width * 0.86
                        x: modelData.role === "user" ? msgList.width * 0.14 : 0
                        radius: 12
                        color: modelData.role === "user" ? win.panel2 : win.panel
                        border.color: modelData.role === "user" ? win.indigo : win.violet
                        implicitHeight: msgText.implicitHeight + 28
                        Column {
                            anchors.fill: parent; anchors.margins: 10; spacing: 2
                            Text { text: (modelData.role === "user" ? "Erin" : "Angel")
                                       + "  ·  " + modelData.stamp
                                   color: win.muted; font.pixelSize: 10 }
                            Text {
                                id: msgText
                                width: parent.width
                                text: backend.markdown(modelData.text)
                                textFormat: Text.RichText
                                color: win.ink; font.pixelSize: win.fs
                                wrapMode: Text.Wrap
                                onLinkActivated: function(link) {
                                    Qt.openUrlExternally(link) }
                            }
                            Row {
                                spacing: 4
                                Repeater {
                                    model: ["♥", "👍", "😂"]
                                    Button {
                                        text: modelData
                                        flat: true
                                        onClicked: {
                                            var c = win.current()
                                            c.messages[msgIndex].reaction = modelData
                                            win.save()
                                            win.toast("Reaction " + modelData + " saved locally.")
                                        }
                                    }
                                }
                            }
                        }
                    }
                    footer: Text {
                        visible: win.typing
                        text: "Angel is typing…"
                        color: win.muted; font.italic: true
                    }
                }
                RowLayout {
                    Layout.fillWidth: true; Layout.margins: 12; spacing: 6
                    Button { text: "📎"; ToolTip.text: "Attach a file for Angel"
                        onClicked: fileDialog.open() }
                    Button { text: "🎙"; ToolTip.text: "Voice note"
                        onClicked: win.toast("Voice lives on the muse.ai page for now — opening it is one ↗ click.") }
                    TextField {
                        id: composer
                        Layout.fillWidth: true
                        placeholderText: "Message (saved locally)…"
                        color: win.ink
                        onAccepted: sendBtn.clicked()
                    }
                    Button {
                        id: sendBtn; text: "Send"; highlighted: true
                        onClicked: {
                            var t = composer.text.trim()
                            if (!t) return
                            var c = win.current()
                            if (c.messages.length === 0 && c.kind !== "main")
                                c.title = backend.chatTitle(t)
                            c.messages.push({ role: "user", text: t,
                                              stamp: backend.nowStamp() })
                            c.updated = backend.nowMs()
                            composer.text = ""
                            if (win.st.settings.clubhouseUrl)
                                win.queueClubhouse(t)
                            win.st.chats = win.st.chats.slice()
                            win.save()
                            msgList.positionViewAtEnd()
                        }
                    }
                }
            }

            RowLayout {
                visible: win.pane === "chat"
                Layout.leftMargin: 12; spacing: 6
                Text { text: win.st.outbox && win.st.outbox.length > 0
                           ? win.st.outbox.length + " message(s) queued — sends when clubhouse answers"
                           : (win.st.settings.clubhouseUrl
                              ? "Clubhouse: " + win.clubhouseStatus
                              : "Offline local chat — set Clubhouse in Settings to message Angel")
                       color: win.muted; font.pixelSize: 11 }
                Button { text: "📥 Inbox (" + win.inbox.length + ")"
                    onClicked: { win.inbox = JSON.parse(backend.inboxJson())
                                 inboxDialog.open() } }
                Button { text: "Open exchange folder"
                    onClicked: backend.openLocalPath(backend.exchangeDir()) }
            }

            // Approvals pane
            ScrollView {
                visible: win.pane === "approvals"
                Layout.fillWidth: true; Layout.fillHeight: true
                ColumnLayout {
                    width: win.width - 300; spacing: 10
                    Text { text: "Approvals"; color: win.ink
                           font.pixelSize: 20; font.bold: true; Layout.margins: 12 }
                    Text { text: "Requests from angelctl / scripts. Pending ones jiggle Angel on Rocky when this window isn't focused."
                           color: win.muted; wrapMode: Text.Wrap; Layout.fillWidth: true
                           Layout.leftMargin: 12 }
                    Repeater {
                        model: win.approvals
                        Rectangle {
                            property var appr: modelData
                            Layout.fillWidth: true; Layout.margins: 12
                            radius: 12; color: win.panel
                            border.color: modelData.state === "pending" ? win.turq : win.muted
                            implicitHeight: apprCol.implicitHeight + 24
                            ColumnLayout {
                                id: apprCol
                                anchors.fill: parent; anchors.margins: 12; spacing: 6
                                Text { text: modelData.title; color: win.ink
                                       font.bold: true; font.pixelSize: 15
                                       wrapMode: Text.Wrap; Layout.fillWidth: true }
                                Text { text: modelData.body; color: win.muted
                                       wrapMode: Text.Wrap; Layout.fillWidth: true }
                                Text { text: "State: " + modelData.state
                                       color: win.muted; font.pixelSize: 11 }
                                RowLayout {
                                    visible: modelData.state === "pending"
                                    Button { text: "Approve"; highlighted: true
                                        onClicked: backend.resolveApproval(modelData.id, "approve") }
                                    Button { text: "Decline"
                                        onClicked: backend.resolveApproval(modelData.id, "decline") }
                                    Repeater {
                                        model: modelData.choices || []
                                        Button { text: modelData
                                            onClicked: backend.resolveApproval(
                                                appr.id, modelData) }
                                    }
                                }
                            }
                        }
                    }
                    Text { visible: win.approvals.length === 0
                           text: "No approvals yet. Try: angelctl approve-request --title \"Test?\""
                           color: win.muted; Layout.margins: 12 }
                }
            }

            // Connectors pane
            ScrollView {
                visible: win.pane === "connectors"
                Layout.fillWidth: true; Layout.fillHeight: true
                ColumnLayout {
                    width: win.width - 300; spacing: 8
                    RowLayout {
                        Layout.margins: 12
                        Text { text: "Connectors"; color: win.ink
                               font.pixelSize: 20; font.bold: true }
                        Button { text: "Refresh"; onClicked: win.refreshConnectors() }
                    }
                    Repeater {
                        model: win.connectors
                        Rectangle {
                            Layout.fillWidth: true; Layout.leftMargin: 12; Layout.rightMargin: 12
                            radius: 10; color: win.panel
                            implicitHeight: connCol.implicitHeight + 20
                            ColumnLayout {
                                id: connCol
                                anchors.fill: parent; anchors.margins: 10; spacing: 3
                                RowLayout {
                                    Rectangle { width: 10; height: 10; radius: 5
                                        color: modelData.status === "connected" ? win.turq
                                            : modelData.status === "configured" ? win.blue
                                            : "#e53935" }
                                    Text { text: modelData.name; color: win.ink
                                           font.bold: true }
                                    Text { text: modelData.status; color: win.muted
                                           font.pixelSize: 11 }
                                }
                                Text { text: modelData.detail; color: win.muted
                                       wrapMode: Text.Wrap; Layout.fillWidth: true
                                       font.pixelSize: 12 }
                                RowLayout {
                                    visible: modelData.name === "Rocky Dock"
                                    Button { text: "Test jiggle"
                                        onClicked: backend.testJiggle() }
                                }
                                RowLayout {
                                    visible: modelData.name === "Desktop Buddy"
                                    TextField { id: buddySay; placeholderText: "Buddy say…"
                                                Layout.preferredWidth: 220 }
                                    Button { text: "Say"
                                        onClicked: win.toast(backend.buddyAction("say", buddySay.text)) }
                                    Button { text: "Dance"
                                        onClicked: win.toast(backend.buddyAction("animate", "dance")) }
                                }
                            }
                        }
                    }
                    Text { text: "Local repos (read-only)"; color: win.ink
                           font.bold: true; Layout.margins: 12 }
                    Repeater {
                        model: win.repos
                        Text { text: modelData.name + "  ·  " + (modelData.branch || "?")
                                   + (modelData.dirty > 0 ? "  ·  " + modelData.dirty + " dirty" : "  ·  clean")
                               color: win.muted; Layout.leftMargin: 12 }
                    }
                }
            }

            // Clubhouse pane
            ColumnLayout {
                visible: win.pane === "clubhouse"
                Layout.fillWidth: true; Layout.fillHeight: true; spacing: 8
                Text { text: "Clubhouse"; color: win.ink; font.pixelSize: 20
                       font.bold: true; Layout.margins: 12 }
                Text { text: win.clubhouseStatus; color: win.muted
                       wrapMode: Text.Wrap; Layout.fillWidth: true; Layout.leftMargin: 12 }
                RowLayout {
                    Layout.leftMargin: 12
                    Text { text: "Room:"; color: win.ink }
                    TextField {
                        text: win.st.settings.clubhouseRoom
                        onEditingFinished: { win.st.settings.clubhouseRoom = text
                                             win.save(); win.loadClubhouse() }
                    }
                    Button { text: "Refresh"; onClicked: win.loadClubhouse() }
                }
                ListView {
                    Layout.fillWidth: true; Layout.fillHeight: true
                    Layout.margins: 12; clip: true; spacing: 6
                    model: win.clubhouseMsgs
                    delegate: Text {
                        width: ListView.view.width
                        text: (modelData.author || modelData.from || "?") + ": "
                            + (modelData.text || modelData.body || "")
                        color: win.ink; wrapMode: Text.Wrap
                    }
                }
                RowLayout {
                    Layout.fillWidth: true; Layout.margins: 12
                    TextField { id: clubComposer; Layout.fillWidth: true
                                placeholderText: "Post to #" + win.st.settings.clubhouseRoom + "…" }
                    Button { text: "Post"; highlighted: true
                        onClicked: {
                            backend.clubhousePost(win.st.settings.clubhouseUrl,
                                backend.loadClubhouseToken(),
                                win.st.settings.clubhouseRoom, clubComposer.text)
                            clubComposer.text = ""
                        } }
                }
            }

            // Local: goals / ideas / library / spaces
            ScrollView {
                visible: win.pane === "local"
                Layout.fillWidth: true; Layout.fillHeight: true
                ColumnLayout {
                    width: win.width - 300; spacing: 8
                    Text { text: "Goals · Ideas · Library (local)"; color: win.ink
                           font.pixelSize: 20; font.bold: true; Layout.margins: 12 }
                    Text { text: "Local lists on this box. The real Goals/Ideas/Library pages are the ↗ entries."
                           color: win.muted; Layout.leftMargin: 12; wrapMode: Text.Wrap
                           Layout.fillWidth: true }
                    RowLayout {
                        Layout.leftMargin: 12
                        TextField { id: goalField; placeholderText: "New goal…"
                                    Layout.preferredWidth: 300 }
                        Button { text: "Add goal"; onClicked: {
                            if (goalField.text.trim()) {
                                win.st.goals.push({ title: goalField.text, done: false })
                                goalField.text = ""; win.st.goals = win.st.goals.slice()
                                win.save() } } }
                    }
                    Repeater {
                        model: win.st.goals
                        RowLayout {
                            Layout.leftMargin: 12
                            CheckBox { checked: modelData.done
                                onToggled: { win.st.goals[index].done = checked; win.save() } }
                            Text { text: modelData.title; color: win.ink }
                        }
                    }
                    RowLayout {
                        Layout.leftMargin: 12
                        TextField { id: ideaField; placeholderText: "New idea…"
                                    Layout.preferredWidth: 300 }
                        Button { text: "Add idea"; onClicked: {
                            if (ideaField.text.trim()) {
                                win.st.ideas.push({ title: ideaField.text })
                                ideaField.text = ""; win.st.ideas = win.st.ideas.slice()
                                win.save() } } }
                    }
                    Repeater {
                        model: win.st.ideas
                        Text { text: "💡 " + modelData.title; color: win.ink
                               Layout.leftMargin: 12 }
                    }
                    Text { text: "Library files (~/workspace/your_files)"; color: win.ink
                           font.bold: true; Layout.margins: 12 }
                    Button { text: "Refresh library"; Layout.leftMargin: 12
                             onClicked: win.refreshConnectors() }
                    Repeater {
                        model: win.library
                        Button { text: (modelData.dir ? "📁 " : "📄 ") + modelData.name
                                 Layout.leftMargin: 12
                                 onClicked: backend.openLocalPath(modelData.path) }
                    }
                }
            }

            // Settings pane (plain, tabbed)
            ColumnLayout {
                visible: win.pane === "settings"
                Layout.fillWidth: true; Layout.fillHeight: true
                TabBar {
                    id: settingsTabs; Layout.fillWidth: true
                    TabButton { text: "General" }
                    TabButton { text: "Connection" }
                    TabButton { text: "Rocky" }
                    TabButton { text: "Identity" }
                    TabButton { text: "Privacy" }
                    TabButton { text: "About" }
                }
                StackLayout {
                    Layout.fillWidth: true; Layout.fillHeight: true
                    currentIndex: settingsTabs.currentIndex
                    // General
                    ScrollView { ColumnLayout {
                        width: win.width - 320; spacing: 8
                        Text { text: "Theme"; color: win.ink; font.bold: true }
                        RowLayout {
                            Repeater { model: ["bright", "dark", "light"]
                                Button { text: modelData
                                    highlighted: win.st.settings.theme === modelData
                                    onClicked: { win.st.settings.theme = modelData
                                                 win.st.settings = Object.assign({}, win.st.settings)
                                                 win.save() } } }
                        }
                        Text { text: "Font size: " + win.fs; color: win.ink }
                        Slider { from: 11; to: 20; stepSize: 1; value: win.fs
                            onMoved: { win.st.settings.fontSize = Math.round(value)
                                       win.st.settings = Object.assign({}, win.st.settings)
                                       win.save() } }
                        Text { text: "Pages open in"; color: win.ink; font.bold: true }
                        RowLayout {
                            Repeater { model: ["default", "pluto", "firefox"]
                                Button { text: modelData
                                    highlighted: win.st.settings.browser === modelData
                                    onClicked: { win.st.settings.browser = modelData
                                                 win.st.settings = Object.assign({}, win.st.settings)
                                                 win.save() } } }
                        }
                        TextField { Layout.fillWidth: true
                            placeholderText: "Browser command override (one program, e.g. pluto)"
                            text: win.st.settings.browserCommand
                            onEditingFinished: { win.st.settings.browserCommand = text; win.save() } }
                        CheckBox { text: "Start Angel on login"; checked: win.st.settings.autostart
                            onToggled: { win.st.settings.autostart = checked
                                         backend.setAutostart(checked); win.save() } }
                        CheckBox { text: "Desktop notifications"; checked: win.st.settings.notifications
                            onToggled: { win.st.settings.notifications = checked; win.save() } }
                        Text { text: "Language (local UI label only)"; color: win.ink }
                        TextField { text: win.st.settings.language
                            onEditingFinished: { win.st.settings.language = text; win.save() } }
                    } }
                    // Connection
                    ScrollView { ColumnLayout {
                        width: win.width - 320; spacing: 8
                        Text { text: "Clubhouse / agent-server"; color: win.ink; font.bold: true }
                        TextField { id: clubUrl; Layout.fillWidth: true
                            placeholderText: "https://infektedpc.tailf1f652.ts.net"
                            text: win.st.settings.clubhouseUrl
                            onEditingFinished: { win.st.settings.clubhouseUrl = text; win.save() } }
                        TextField { id: clubToken; Layout.fillWidth: true
                            placeholderText: "Clubhouse token (stored 0600, never shown again)"
                            echoMode: TextInput.Password }
                        RowLayout {
                            Button { text: "Save token"
                                onClicked: { backend.saveClubhouseToken(clubToken.text)
                                             clubToken.text = ""
                                             win.toast("Token saved (0600).") } }
                            Button { text: "Test connection"
                                onClicked: backend.clubhouseTest(
                                    win.st.settings.clubhouseUrl,
                                    backend.loadClubhouseToken()) }
                        }
                        Text { text: win.clubhouseStatus; color: win.muted
                               wrapMode: Text.Wrap; Layout.fillWidth: true }
                        Text { text: "Muse pages need no setup here — they open in your browser, signed in there."
                               color: win.muted; wrapMode: Text.Wrap; Layout.fillWidth: true }
                    } }
                    // Rocky
                    ScrollView { ColumnLayout {
                        width: win.width - 320; spacing: 8
                        CheckBox { text: "Jiggle Angel on Rocky when approval arrives"
                            checked: win.st.settings.jiggleOnApproval
                            onToggled: { win.st.settings.jiggleOnApproval = checked; win.save() } }
                        CheckBox { text: "Badge count on Rocky icon"
                            checked: win.st.settings.badgeOnApproval
                            onToggled: { win.st.settings.badgeOnApproval = checked; win.save() } }
                        Button { text: "Test jiggle"; onClicked: backend.testJiggle() }
                    } }
                    // Identity
                    ScrollView { ColumnLayout {
                        width: win.width - 320; spacing: 8
                        Text { text: "Agent name (local label)"; color: win.ink }
                        TextField { text: win.st.settings.agentName
                            onEditingFinished: { win.st.settings.agentName = text
                                                 win.st.settings = Object.assign({}, win.st.settings)
                                                 win.save() } }
                        Text { text: "Vibe (local note)"; color: win.ink }
                        TextField { Layout.fillWidth: true; text: win.st.settings.agentVibe
                            onEditingFinished: { win.st.settings.agentVibe = text; win.save() } }
                        Text { text: "Proactivity"; color: win.ink }
                        RowLayout { Repeater { model: ["quiet", "balanced", "eager"]
                            Button { text: modelData
                                highlighted: win.st.settings.proactivity === modelData
                                onClicked: { win.st.settings.proactivity = modelData
                                             win.st.settings = Object.assign({}, win.st.settings)
                                             win.save() } } } }
                        Text { text: "Real identity/memory editing lives on the muse.ai Identity page (↗)."
                               color: win.muted; wrapMode: Text.Wrap; Layout.fillWidth: true }
                        Button { text: "↗ Open Identity page"
                                 onClicked: win.openEntry("identity") }
                    } }
                    // Privacy
                    ScrollView { ColumnLayout {
                        width: win.width - 320; spacing: 8
                        Text { text: "Privacy & data"; color: win.ink; font.bold: true }
                        Text { text: "Local data: " + backend.configPath()
                                   + "\nNo telemetry of ours. No Muse credentials are ever collected here — sign-in is your browser's."
                               color: win.muted; wrapMode: Text.Wrap; Layout.fillWidth: true }
                        Button { text: "Open local data folder"
                                 onClicked: backend.openLocalPath(backend.configPath()) }
                        Button { text: "↗ Data controls / subscription (web)"
                                 onClicked: win.openEntry("subscription") }
                    } }
                    // About
                    ScrollView { ColumnLayout {
                        width: win.width - 320; spacing: 8
                        Text { text: "Angel " + backend.version; color: win.ink
                               font.bold: true; font.pixelSize: 16 }
                        Text { text: "Standalone Linux shell for Angel. Native approvals, connectors and clubhouse; Muse pages open in your browser. GPL-3.0-or-later."
                               color: win.muted; wrapMode: Text.Wrap; Layout.fillWidth: true }
                        Button { text: "↗ Open muse.ai"
                                 onClicked: win.openEntry("chat") }
                    } }
                }
            }
        }
    }

    Rectangle {
        visible: win.toastText !== ""
        anchors.bottom: parent.bottom; anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottomMargin: 18
        width: toastLabel.implicitWidth + 28; height: 36; radius: 18
        color: win.indigo
        Text { id: toastLabel; anchors.centerIn: parent
               text: win.toastText; color: "white"; font.pixelSize: 13 }
    }
    FileDialog {
        id: fileDialog
        title: "Attach a file for Angel"
        onAccepted: win.attachPath(selectedFile.toString())
    }
    DropArea {
        anchors.fill: parent
        onDropped: function(drop) {
            if (drop.hasUrls && drop.urls.length > 0)
                win.attachPath(drop.urls[0].toString())
        }
    }
    Dialog {
        id: renameDialog
        property string chatId: ""
        title: "Rename chat"; modal: true
        standardButtons: Dialog.Ok | Dialog.Cancel
        TextField { id: renameField; width: 280 }
        onAccepted: {
            for (var i = 0; i < win.st.chats.length; i++)
                if (win.st.chats[i].id === chatId) win.st.chats[i].title = renameField.text
            win.st.chats = win.st.chats.slice(); win.save()
        }
    }
    Dialog {
        id: inboxDialog
        title: "Files from Angel (~/AngelExchange/inbox)"
        modal: true; width: 520
        ColumnLayout {
            width: 480; spacing: 6
            Text { text: "Received files are never opened automatically. Save a copy, then open it yourself."
                   color: win.muted; wrapMode: Text.Wrap; Layout.fillWidth: true }
            Repeater {
                model: win.inbox
                RowLayout {
                    Image { visible: modelData.image
                            source: modelData.image ? "file://" + modelData.path : ""
                            Layout.preferredWidth: 64; Layout.preferredHeight: 48
                            fillMode: Image.PreserveAspectCrop }
                    Text { text: modelData.name + " (" + modelData.size + " B)"
                           color: win.ink; Layout.fillWidth: true }
                    Button { text: "Save copy"
                        onClicked: win.toast(backend.saveInboxFile(modelData.name)) }
                }
            }
            Text { visible: win.inbox.length === 0
                   text: "Inbox empty."; color: win.muted }
        }
    }
    Shortcut { sequence: "Ctrl+K"; onActivated: win.toast("Search is in the sidebar, top left.") }
    Shortcut { sequence: "Ctrl+J"; onActivated: win.pane = "chat" }
    Shortcut { sequence: "Ctrl+,"; onActivated: win.pane = "settings" }
}
