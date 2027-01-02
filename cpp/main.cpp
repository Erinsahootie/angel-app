// Angel app — Qt6 host shim.
// Copyright (C) 2026 Swirlbase Software and contributors
// SPDX-License-Identifier: GPL-3.0-or-later
// Native shell: local state, approvals API, clubhouse bridge,
// connectors status, page launchers (pages open in the maintainer's browser).
// No embedded webview, no credential collection for Muse itself.
#include <QApplication>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QClipboard>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QProcess>
#include <QQuickWindow>
#include <QSGRendererInterface>
#include <QStandardPaths>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTimer>
#include <QCryptographicHash>
#include <QUrl>
#include <QUuid>
#include <QRegularExpression>
#include <QSet>
#include <cstdio>

extern "C" {
char *angel_markdown_html(const char *text);
char *angel_version();
char *angel_chat_title(const char *text);
bool angel_valid_clubhouse_url(const char *u);
void angel_free_string(char *p);
}
// Takes the rust.
static QString takeRust(char *p) {
    QString s = QString::fromUtf8(p ? p : "");
    angel_free_string(p);
    return s;
}
// Returns the configuration directory.
static QString configDir() {
    QString d = QStandardPaths::writableLocation(QStandardPaths::AppConfigLocation);
    QDir().mkpath(d);
    return d;
}
// Runs the cmd.
static QString runCmd(const QString &prog, const QStringList &args, int ms = 2500) {
    QProcess p;
    p.start(prog, args);
    if (!p.waitForFinished(ms)) { p.kill(); return QString(); }
    return QString::fromUtf8(p.readAllStandardOutput() + p.readAllStandardError()).trimmed();
}
// Returns whether the named program is available on PATH.
static bool which(const QString &prog) {
    return !QStandardPaths::findExecutable(prog).isEmpty();
}

// Defines the backend object exposed to the QML UI.
class Backend : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString version READ version CONSTANT)
    Q_PROPERTY(int pendingApprovals READ pendingApprovals NOTIFY approvalsChanged)
    Q_PROPERTY(bool windowActive READ windowActive WRITE setWindowActive NOTIFY windowActiveChanged)
public:
    Backend() {
        loadState();
        ensureToken();
        startServer();
        net = new QNetworkAccessManager(this);
        loadApiState();
        auto *poll = new QTimer(this);
        connect(poll, &QTimer::timeout, this, [this]() { transportPoll(); });
        poll->start(15000);
        QTimer::singleShot(3000, this, [this]() { transportPoll(); });
    }
    // Returns the product version string.
    QString version() { return takeRust(angel_version()); }
    // Returns the pending approvals.
    int pendingApprovals() const {
        int n = 0;
        for (auto v : approvals) if (v.toObject()["state"] == "pending") n++;
        return n;
    }
    // Returns the window active.
    bool windowActive() const { return active; }
    // Sets the window active.
    void setWindowActive(bool a) { if (active != a) { active = a; emit windowActiveChanged(); } }

    // ---- state persistence (JSON in XDG config) ----
    // UI link (QML-callable): loads the state JSON.
    Q_INVOKABLE QString loadStateJson() {
        QFile f(configDir() + "/state.json");
        if (f.open(QIODevice::ReadOnly)) return QString::fromUtf8(f.readAll());
        return "{}";
    }
    // UI link (QML-callable): saves the state JSON.
    Q_INVOKABLE void saveStateJson(const QString &json) {
        QFile f(configDir() + "/state.json");
        if (f.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
            f.write(json.toUtf8());
            f.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
        }
        QJsonDocument d = QJsonDocument::fromJson(json.toUtf8());
        settings = d.object()["settings"].toObject();
    }
    // UI link (QML-callable): returns the markdown.
    Q_INVOKABLE QString markdown(const QString &t) {
        return takeRust(angel_markdown_html(t.toUtf8().constData()));
    }
    // UI link (QML-callable): returns the chat title.
    Q_INVOKABLE QString chatTitle(const QString &t) {
        return takeRust(angel_chat_title(t.toUtf8().constData()));
    }
    // UI link (QML-callable): returns the current timestamp as display text.
    Q_INVOKABLE QString nowStamp() {
        return QDateTime::currentDateTime().toString("yyyy-MM-dd HH:mm");
    }
    // UI link (QML-callable): returns the current time in milliseconds since the epoch.
    Q_INVOKABLE qint64 nowMs() { return QDateTime::currentMSecsSinceEpoch(); }
    // UI link (QML-callable): creates a new unique ID with the given prefix.
    Q_INVOKABLE QString newId(const QString &prefix) {
        return prefix + "-" + QUuid::createUuid().toString(QUuid::WithoutBraces).left(8);
    }
    // UI link (QML-callable): returns the configuration path.
    Q_INVOKABLE QString configPath() { return configDir(); }
    // UI link (QML-callable): returns the home path.
    Q_INVOKABLE QString homePath() { return QDir::homePath(); }

    // ---- approvals ----
    // UI link (QML-callable): returns the approvals JSON.
    Q_INVOKABLE QString approvalsJson() {
        return QString::fromUtf8(QJsonDocument(approvals).toJson(QJsonDocument::Compact));
    }
    // UI link (QML-callable): returns the messages JSON.
    Q_INVOKABLE QString messagesJson() {
        return QString::fromUtf8(QJsonDocument(apiMessages).toJson(QJsonDocument::Compact));
    }
    // UI link (QML-callable): returns the API status JSON.
    Q_INVOKABLE QString apiStatusJson() { return statusJson(); }
    // UI link (QML-callable): resolves the approval.
    Q_INVOKABLE void resolveApproval(const QString &id, const QString &choice) {
        for (int i = 0; i < approvals.size(); i++) {
            QJsonObject a = approvals[i].toObject();
            if (a["id"] == id && a["state"] == "pending") {
                a["state"] = choice == "approve" ? "approved"
                    : choice == "decline" ? "declined" : "chosen:" + choice;
                a["resolvedMs"] = nowMs();
                approvals[i] = a;
            }
        }
        saveApprovals();
        emit approvalsChanged();
        updateRocky();
    }
    Q_INVOKABLE void requestApproval(const QString &title, const QString &body,
                                     const QString &choicesCsv) {
        addApproval(title, body, choicesCsv.isEmpty()
            ? QJsonArray() : QJsonArray::fromStringList(choicesCsv.split(",")));
    }

    // ---- pages open in the maintainer's browser (argv, never shell) ----
    // UI link (QML-callable): opens the page.
    Q_INVOKABLE QString openPage(const QString &entry, const QString &configuredUrl) {
        QString url = pageUrl(entry, configuredUrl);
        QString choice = settings["browser"].toString("default");
        QString overrideCmd = settings["browserCommand"].toString();
        QString prog; QString label;
        if (!overrideCmd.trimmed().isEmpty()) {
            prog = overrideCmd.trimmed().split(' ').first();
            label = prog;
        } else if (choice == "pluto") { prog = "pluto"; label = "Pluto"; }
        else if (choice == "firefox") { prog = "firefox"; label = "Firefox"; }
        else { prog = "xdg-open"; label = "your browser"; }
        if (!which(prog)) {
            // Honest fallback chain, named in the toast.
            if (which("xdg-open")) { prog = "xdg-open"; label = "your browser (fallback)"; }
            else return "No browser found to open " + url;
        }
        bool ok = QProcess::startDetached(prog, {url});
        return ok ? "Opening in " + label + "…"
                  : "Could not start " + prog;
    }
    // Returns the page URL.
    QString pageUrl(const QString &entry, const QString &configured) {
        if (configured.startsWith("https://") || configured.startsWith("http://localhost"))
            return configured;
        if (entry == "library" || entry == "spaces" || entry == "artifacts")
            return "https://muse.ai/artifacts";
        if (entry == "subscription") return "https://muse.ai/subscriptions";
        return "https://muse.ai";
    }
    // UI link (QML-callable): opens the local path.
    Q_INVOKABLE void openLocalPath(const QString &path) {
        QProcess::startDetached("xdg-open", {path});
    }

    // ---- Rocky ----
    // Returns the rocky.
    void rocky(const QStringList &args) {
        if (which("rocky-dockctl"))
            QProcess::startDetached("rocky-dockctl", args);
    }
    // Updates the rocky.
    void updateRocky() {
        int n = pendingApprovals();
        if (settings["badgeOnApproval"].toBool(true))
            rocky({"badge", "angel", QString::number(n)});
        if (n == 0) {
            rocky({"jiggle", "--stop", "angel"});
            rocky({"clear", "angel"});
            if (settings["badgeOnApproval"].toBool(true))
                rocky({"badge", "angel", "0"});
        }
    }
    // UI link (QML-callable): verifies that jiggle.
    Q_INVOKABLE void testJiggle() {
        rocky({"jiggle", "angel", "--reason", "Angel test jiggle"});
    }

    // ---- notifications ----
    // Notifies the requested operation.
    void notify(const QString &title, const QString &body) {
        if (!settings["notifications"].toBool(true)) return;
        if (which("notify-send"))
            QProcess::startDetached("notify-send", {"-a", "Angel", title, body});
    }

    // ---- clubhouse bridge (optional, token 0600, never echoed) ----
    // UI link (QML-callable): returns the clubhouse test.
    Q_INVOKABLE void clubhouseTest(const QString &url, const QString &token) {
        clubhouse(url, token, "GET", "/rooms", "", "test");
    }
    // UI link (QML-callable): returns the clubhouse rooms.
    Q_INVOKABLE void clubhouseRooms(const QString &url, const QString &token) {
        clubhouse(url, token, "GET", "/rooms", "", "rooms");
    }
    Q_INVOKABLE void clubhouseMessages(const QString &url, const QString &token,
                                       const QString &room) {
        clubhouse(url, token, "GET", "/rooms/" + room + "/messages", "", "messages");
    }
    Q_INVOKABLE void clubhousePost(const QString &url, const QString &token,
                                   const QString &room, const QString &text) {
        QJsonObject o; o["text"] = text;
        clubhouse(url, token, "POST", "/rooms/" + room + "/messages",
                  QString::fromUtf8(QJsonDocument(o).toJson(QJsonDocument::Compact)),
                  "post");
    }
    void clubhouse(const QString &url, const QString &token, const QString &method,
                   const QString &path, const QString &body, const QString &tag) {
        if (!angel_valid_clubhouse_url(url.toUtf8().constData())) {
            emit clubhouseResult(tag, false,
                "Clubhouse URL must be https (or http on localhost/tailnet).", "");
            return;
        }
        QNetworkRequest req(QUrl(url + path));
        req.setHeader(QNetworkRequest::ContentTypeHeader, "application/json");
        if (!token.isEmpty())
            req.setRawHeader("Authorization", ("Bearer " + token).toUtf8());
        req.setTransferTimeout(8000);
        QNetworkReply *r = method == "POST"
            ? net->post(req, body.toUtf8()) : net->get(req);
        connect(r, &QNetworkReply::finished, this, [this, r, tag]() {
            QString payload = QString::fromUtf8(r->readAll());
            bool ok = r->error() == QNetworkReply::NoError;
            QString msg = ok ? "Clubhouse answering."
                : "Clubhouse unreachable — is the VPN on, and the server up?";
            if (tag.startsWith("api-")) transportHandle(tag, ok, payload);
            else emit clubhouseResult(tag, ok, msg, ok ? payload : "");
            r->deleteLater();
        });
    }
    // UI link (QML-callable): saves the clubhouse token.
    Q_INVOKABLE void saveClubhouseToken(const QString &token) {
        QFile f(configDir() + "/clubhouse-token");
        if (f.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
            f.write(token.toUtf8());
            f.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
        }
    }
    // UI link (QML-callable): loads the clubhouse token.
    Q_INVOKABLE QString loadClubhouseToken() {
        QFile f(configDir() + "/clubhouse-token");
        if (f.open(QIODevice::ReadOnly)) return QString::fromUtf8(f.readAll()).trimmed();
        return "";
    }

    // ---- connectors status (read-only checks, safe actions) ----
    // UI link (QML-callable): returns the connectors JSON.
    Q_INVOKABLE QString connectorsJson() {
        QJsonArray out;
        auto card = [&](const QString &name, const QString &status,
                        const QString &detail) {
            QJsonObject o; o["name"] = name; o["status"] = status;
            o["detail"] = detail; out.append(o);
        };
        // Rocky
        if (which("rocky-dockctl")) {
            QString s = runCmd("rocky-dockctl", {"state"});
            card("Rocky Dock", s.isEmpty() ? "offline" : "connected",
                 s.isEmpty() ? "ctl present, dock not answering"
                             : "backend answering; jiggle/badge ready");
        } else card("Rocky Dock", "not installed", "rocky-dockctl not found");
        // Buddy
        if (which("buddyctl")) {
            QString s = runCmd("buddyctl", {"state"});
            card("Desktop Buddy", s.isEmpty() ? "offline" : "connected",
                 s.isEmpty() ? "buddyctl present, buddy not answering"
                             : "buddy answering");
        } else card("Desktop Buddy", "not installed", "buddyctl not found");
        // Clubhouse (configured?)
        QString curl_ = settings["clubhouseUrl"].toString();
        card("Clubhouse", curl_.isEmpty() ? "not configured" : "configured",
             curl_.isEmpty() ? "set URL + token in Settings > Connection"
                             : "use Test in the Clubhouse pane");
        // Tok tools
        bool tok = which("tokindex") || QFile::exists(QDir::homePath() + "/workspace/tok-tools/tokrun.py");
        card("Tok tools", tok ? "connected" : "not installed",
             tok ? "tok-tools present (dogfood via tokrun)"
                 : "no tok-tools found");
        // Git / GitHub
        QString gh = which("gh") ? runCmd("gh", {"auth", "status"}) : "";
        card("GitHub (gh)", !which("gh") ? "not installed"
                 : gh.contains("Logged in") ? "connected" : "offline",
             !which("gh") ? "gh not found"
                 : gh.contains("Logged in") ? "gh logged in (account not shown)"
                                            : "gh present, not logged in");
        // System
        QString mem = runCmd("sh", {"-c", "free -h | awk 'NR==2{print $3\" / \"$2}'"});
        QString disk = runCmd("sh", {"-c", "df -h / | awk 'NR==2{print $3\" / \"$2\" (\"$5\")}'"});
        QString gpu = runCmd("sh", {"-c", "lspci 2>/dev/null | grep -i -E 'vga|3d' | head -1"});
        card("System", "connected",
             QString("RAM %1 · disk %2%3").arg(mem, disk,
                 gpu.isEmpty() ? "" : " · " + gpu.section(": ", -1)));
        // Browser
        card("Browser", (which("pluto") || which("firefox")) ? "connected" : "offline",
             QString("Pluto %1 · Firefox %2 · pages open in %3")
                 .arg(which("pluto") ? "found" : "not found",
                      which("firefox") ? "found" : "not found",
                      settings["browser"].toString("default")));
        // Files / Library
        QString lib = QDir::homePath() + "/workspace/your_files";
        card("Files / Library", QDir(lib).exists() ? "connected" : "offline",
             QDir(lib).exists() ? lib : "no ~/workspace/your_files yet");
        return QString::fromUtf8(QJsonDocument(out).toJson(QJsonDocument::Compact));
    }
    // UI link (QML-callable): returns the repos JSON.
    Q_INVOKABLE QString reposJson() {
        QJsonArray out;
        QString base = settings["reposPath"].toString(QDir::homePath() + "/workspace");
        QDir d(base);
        for (auto &name : d.entryList(QDir::Dirs | QDir::NoDotAndDotDot)) {
            QString path = base + "/" + name;
            if (!QDir(path + "/.git").exists()) continue;
            QString branch = runCmd("git", {"-C", path, "branch", "--show-current"}, 1500);
            QString dirty = runCmd("git", {"-C", path, "status", "--porcelain"}, 1500);
            int n = dirty.isEmpty() ? 0 : dirty.count('\n') + 1;
            QJsonObject o; o["name"] = name; o["branch"] = branch;
            o["dirty"] = n; o["path"] = path;
            out.append(o);
            if (out.size() >= 40) break;
        }
        return QString::fromUtf8(QJsonDocument(out).toJson(QJsonDocument::Compact));
    }
    // UI link (QML-callable): returns the library JSON.
    Q_INVOKABLE QString libraryJson() {
        QJsonArray out;
        QString base = QDir::homePath() + "/workspace/your_files";
        QDir d(base);
        for (auto &fi : d.entryInfoList(QDir::Files | QDir::Dirs | QDir::NoDotAndDotDot,
                                        QDir::Time)) {
            QJsonObject o; o["name"] = fi.fileName(); o["path"] = fi.absoluteFilePath();
            o["dir"] = fi.isDir();
            out.append(o);
            if (out.size() >= 60) break;
        }
        return QString::fromUtf8(QJsonDocument(out).toJson(QJsonDocument::Compact));
    }
    // UI link (QML-callable): returns the buddy action.
    Q_INVOKABLE QString buddyAction(const QString &action, const QString &arg) {
        if (!which("buddyctl")) return "Desktop Buddy not installed.";
        if (action == "say") { runCmd("buddyctl", {"say", arg}); return "Buddy said it."; }
        if (action == "animate") { runCmd("buddyctl", {"animate", arg}); return "Buddy animated."; }
        return "Unknown buddy action.";
    }
    // UI link (QML-callable): sets the autostart.
    Q_INVOKABLE void setAutostart(bool on) {
        QString dir = QStandardPaths::writableLocation(QStandardPaths::ConfigLocation)
            + "/autostart";
        QDir().mkpath(dir);
        QString file = dir + "/angel.desktop";
        if (on) {
            QFile f(file);
            if (f.open(QIODevice::WriteOnly | QIODevice::Truncate))
                f.write("[Desktop Entry]\nType=Application\nName=Angel\n"
                        "Exec=angel\nIcon=angel\nX-GNOME-Autostart-enabled=true\n");
        } else QFile::remove(file);
    }

    // ---- file exchange (clubhouse has no upload API) ----
    // UI link (QML-callable): returns the exchange directory.
    Q_INVOKABLE QString exchangeDir() {
        QString d = QDir::homePath() + "/AngelExchange";
        QDir().mkpath(d + "/outbox");
        QDir().mkpath(d + "/inbox");
        return d;
    }
    // UI link (QML-callable): attaches the file.
    Q_INVOKABLE QString attachFile(const QString &path) {
        QString src = QUrl(path).isLocalFile() ? QUrl(path).toLocalFile() : path;
        QFileInfo fi(src);
        QJsonObject o;
        if (!fi.exists() || !fi.isFile()) { o["ok"] = false; o["error"] = "file not found"; }
        else if (fi.size() > 200LL * 1024 * 1024) { o["ok"] = false; o["error"] = "over 200 MB limit"; }
        else {
            QFile f(src);
            if (!f.open(QIODevice::ReadOnly)) { o["ok"] = false; o["error"] = "cannot read file"; }
            else {
                QByteArray data = f.readAll();
                QString sha = QString::fromLatin1(
                    QCryptographicHash::hash(data, QCryptographicHash::Sha256).toHex());
                QString dest = exchangeDir() + "/outbox/" + fi.fileName();
                int n = 1;
                while (QFile::exists(dest))
                    dest = exchangeDir() + "/outbox/" + fi.completeBaseName()
                         + "-" + QString::number(n++) + "." + fi.suffix();
                QFile out(dest);
                if (out.open(QIODevice::WriteOnly)) {
                    out.write(data);
                    o["ok"] = true; o["name"] = QFileInfo(dest).fileName();
                    o["sha256"] = sha; o["size"] = fi.size(); o["path"] = dest;
                } else { o["ok"] = false; o["error"] = "cannot write outbox"; }
            }
        }
        return QString::fromUtf8(QJsonDocument(o).toJson(QJsonDocument::Compact));
    }
    // UI link (QML-callable): returns the inbox JSON.
    Q_INVOKABLE QString inboxJson() {
        QJsonArray out;
        QDir d(exchangeDir() + "/inbox");
        for (auto &fi : d.entryInfoList(QDir::Files, QDir::Time)) {
            QJsonObject o; o["name"] = fi.fileName();
            o["path"] = fi.absoluteFilePath(); o["size"] = fi.size();
            QString suf = fi.suffix().toLower();
            o["image"] = (suf == "png" || suf == "jpg" || suf == "jpeg"
                          || suf == "webp" || suf == "gif");
            out.append(o);
        }
        return QString::fromUtf8(QJsonDocument(out).toJson(QJsonDocument::Compact));
    }
    // UI link (QML-callable): saves the inbox file.
    Q_INVOKABLE QString saveInboxFile(const QString &name) {
        // Copy to ~/Downloads; never open/execute received files.
        QString src = exchangeDir() + "/inbox/" + QFileInfo(name).fileName();
        QString dest = QStandardPaths::writableLocation(
            QStandardPaths::DownloadLocation) + "/" + QFileInfo(name).fileName();
        if (QFile::exists(dest)) QFile::remove(dest);
        return QFile::copy(src, dest) ? "Saved to " + dest
                                      : "Could not save " + name;
    }
    // UI link (QML-callable): copies the text.
    Q_INVOKABLE void copyText(const QString &t) {
        QGuiApplication::clipboard()->setText(t);
    }

signals:
    void approvalsChanged();
    void messagesChanged();
    void windowActiveChanged();
    void clubhouseResult(const QString &tag, bool ok, const QString &msg,
                         const QString &payload);
    void toast(const QString &msg);

private:
    QJsonArray approvals;
    QJsonArray apiMessages;
    QJsonArray apiFiles;
    QSet<QString> transportSeen;
    QString transportRoom; // resolved: angel if it exists, else general
    QJsonObject settings;
    QNetworkAccessManager *net = nullptr;
    QTcpServer *server = nullptr;
    QString token;
    bool active = true;

    // Loads the state.
    void loadState() {
        QJsonDocument d = QJsonDocument::fromJson(loadStateJson().toUtf8());
        settings = d.object()["settings"].toObject();
        QFile f(configDir() + "/approvals.json");
        if (f.open(QIODevice::ReadOnly))
            approvals = QJsonDocument::fromJson(f.readAll()).array();
    }
    // Saves the approvals.
    void saveApprovals() {
        QFile f(configDir() + "/approvals.json");
        if (f.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
            f.write(QJsonDocument(approvals).toJson(QJsonDocument::Compact));
            f.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
        }
    }
    // Returns the ensure token.
    void ensureToken() {
        QString path = configDir() + "/token";
        QFile f(path);
        if (f.open(QIODevice::ReadOnly)) token = QString::fromUtf8(f.readAll()).trimmed();
        if (token.isEmpty()) {
            token = QUuid::createUuid().toString(QUuid::WithoutBraces)
                  + QUuid::createUuid().toString(QUuid::WithoutBraces);
            QFile w(path);
            if (w.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
                w.write(token.toUtf8());
                w.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
            }
        }
    }
    QString addApproval(const QString &title, const QString &body,
                     const QJsonArray &choices) {
        QJsonObject a;
        a["id"] = newId("appr");
        a["title"] = title.left(200);
        a["body"] = body.left(8000);
        a["choices"] = choices;
        a["state"] = "pending";
        a["createdMs"] = nowMs();
        approvals.prepend(a);
        saveApprovals();
        emit approvalsChanged();
        if (!active) {
            if (settings["jiggleOnApproval"].toBool(true))
                rocky({"jiggle", "angel", "--reason",
                       "Angel needs approval: " + title.left(80)});
            notify("Angel needs approval", title);
        }
        updateRocky();
        emit toast("Approval requested: " + title);
        return a["id"].toString();
    }
    // Returns the status JSON.
    QString statusJson() {
        QJsonObject o;
        o["ok"] = true; o["api"] = "1";
        o["version"] = version();
        o["pendingApprovals"] = pendingApprovals();
        o["messages"] = apiMessages.size();
        o["rocky"] = which("rocky-dockctl");
        o["transportRoom"] = transportRoom.isEmpty()
            ? settings["angelApiRoom"].toString("angel") : transportRoom;
        return QString::fromUtf8(QJsonDocument(o).toJson(QJsonDocument::Compact));
    }
    // Returns the error JSON.
    static QString errJson(const QString &code, const QString &msg) {
        QJsonObject e; e["code"] = code; e["message"] = msg;
        QJsonObject o; o["ok"] = false; o["api"] = "1"; o["error"] = e;
        return QString::fromUtf8(QJsonDocument(o).toJson(QJsonDocument::Compact));
    }
    // Loads the API state.
    void loadApiState() {
        QFile f(configDir() + "/api-state.json");
        if (f.open(QIODevice::ReadOnly)) {
            QJsonObject o = QJsonDocument::fromJson(f.readAll()).object();
            apiMessages = o["messages"].toArray();
            apiFiles = o["files"].toArray();
            for (auto v : o["transportSeen"].toArray())
                transportSeen.insert(v.toString());
        }
    }
    // Saves the API state.
    void saveApiState() {
        QJsonObject o;
        o["messages"] = apiMessages; o["files"] = apiFiles;
        QJsonArray seen;
        for (auto &id : transportSeen) seen.append(id);
        while (seen.size() > 500) seen.removeFirst();
        o["transportSeen"] = seen;
        QFile f(configDir() + "/api-state.json");
        if (f.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
            f.write(QJsonDocument(o).toJson(QJsonDocument::Compact));
            f.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
        }
    }
    // Shared API dispatch: local HTTP and clubhouse transport both land
    // here. Returns {httpCode, json}. Inputs validated, argv only.
    QPair<int, QString> apiDispatch(const QString &op, const QJsonObject &o,
                                    const QString &pathId = "") {
        if (op == "status") return {200, statusJson()};
        if (op == "message.create" || op == "message") {
            QString text = o["text"].toString();
            if (text.trimmed().isEmpty()) return {400, errJson("bad_request", "text required")};
            if (text.size() > 8000) return {400, errJson("bad_request", "text too long (8000 max)")};
            QJsonObject m;
            m["id"] = newId("msg"); m["text"] = text;
            m["from"] = o["from"].toString("api").left(40);
            m["createdMs"] = nowMs();
            apiMessages.prepend(m);
            while (apiMessages.size() > 200) apiMessages.removeLast();
            saveApiState(); emit messagesChanged();
            emit toast("Message from " + m["from"].toString());
            if (!active) notify("Angel message", text.left(120));
            QJsonObject r; r["ok"] = true; r["api"] = "1"; r["id"] = m["id"];
            return {200, QString::fromUtf8(QJsonDocument(r).toJson(QJsonDocument::Compact))};
        }
        if (op == "message.list") {
            QJsonObject r; r["ok"] = true; r["api"] = "1";
            r["messages"] = apiMessages;
            return {200, QString::fromUtf8(QJsonDocument(r).toJson(QJsonDocument::Compact))};
        }
        if (op == "approval.create" || op == "approve-request") {
            QString title = o["title"].toString();
            if (title.trimmed().isEmpty())
                return {400, errJson("bad_request", "title required")};
            if (o["choices"].toArray().size() > 8)
                return {400, errJson("bad_request", "too many choices (8 max)")};
            QString id = addApproval(title, o["body"].toString(),
                                     o["choices"].toArray());
            QJsonObject r; r["ok"] = true; r["api"] = "1"; r["id"] = id;
            return {200, QString::fromUtf8(QJsonDocument(r).toJson(QJsonDocument::Compact))};
        }
        if (op == "approval.list" || op == "approvals.list") {
            QJsonObject r; r["ok"] = true; r["api"] = "1";
            r["pending"] = pendingApprovals(); r["approvals"] = approvals;
            return {200, QString::fromUtf8(QJsonDocument(r).toJson(QJsonDocument::Compact))};
        }
        if (op == "approval.resolve") {
            QString id = pathId.isEmpty() ? o["id"].toString() : pathId;
            QString choice = o["choice"].toString();
            if (id.isEmpty() || choice.isEmpty())
                return {400, errJson("bad_request", "id and choice required")};
            bool found = false;
            for (auto v : approvals)
                if (v.toObject()["id"] == id) found = true;
            if (!found) return {404, errJson("not_found", "no such approval")};
            resolveApproval(id, choice);
            return {200, "{\"ok\":true,\"api\":\"1\"}"};
        }
        if (op == "jiggle") {
            QString target = o["target"].toString("angel");
            static const QRegularExpression okRe("^[A-Za-z0-9][A-Za-z0-9._-]{0,119}$");
            if (!okRe.match(target).hasMatch() || target.contains(".."))
                return {400, errJson("bad_request", "bad jiggle target")};
            int secs = o["seconds"].toInt(0);
            if (secs < 0 || secs > 300)
                return {400, errJson("bad_request", "seconds 0-300")};
            QStringList args = {"jiggle", target};
            if (secs > 0) args << QString::number(secs);
            QString reason = o["reason"].toString().left(160);
            if (!reason.trimmed().isEmpty()) args << "--reason" << reason;
            if (!which("rocky-dockctl"))
                return {503, errJson("unavailable", "rocky-dockctl not installed")};
            rocky(args);
            return {200, "{\"ok\":true,\"api\":\"1\"}"};
        }
        if (op == "file.announce" || op == "files.announce") {
            QString name = o["name"].toString();
            QString sha = o["sha256"].toString();
            qint64 size = (qint64)o["size"].toDouble(0);
            static const QRegularExpression shaRe("^[0-9a-fA-F]{64}$");
            if (name.isEmpty() || QFileInfo(name).fileName() != name
                || name == "." || name == "..")
                return {400, errJson("bad_request", "name must be a plain file name")};
            if (size < 0 || size > 200LL * 1024 * 1024)
                return {400, errJson("bad_request", "size over 200 MB limit")};
            if (!shaRe.match(sha).hasMatch())
                return {400, errJson("bad_request", "sha256 must be 64 hex chars")};
            QJsonObject f;
            f["name"] = name; f["size"] = size; f["sha256"] = sha;
            f["from"] = o["from"].toString("api").left(40);
            f["createdMs"] = nowMs();
            apiFiles.prepend(f);
            while (apiFiles.size() > 100) apiFiles.removeLast();
            saveApiState();
            emit toast("File announced: " + name);
            return {200, "{\"ok\":true,\"api\":\"1\"}"};
        }
        if (op == "file.list") {
            QJsonObject r; r["ok"] = true; r["api"] = "1"; r["files"] = apiFiles;
            return {200, QString::fromUtf8(QJsonDocument(r).toJson(QJsonDocument::Compact))};
        }
        return {404, errJson("not_found", "unknown op: " + op.left(60))};
    }
    // ---- clubhouse transport: ANGEL-API v1 JSON lines ----
    // Watches the configured room (default #angel, falls back to
    // #general), executes request lines, posts result lines. Seen
    // request ids persist so restarts never re-execute.
    void transportPoll() {
        QString url = settings["clubhouseUrl"].toString();
        if (url.isEmpty()) return;
        if (!settings["angelApiTransport"].toBool(true)) return;
        QString tok = loadClubhouseToken();
        if (tok.isEmpty()) return;
        QString want = settings["angelApiRoom"].toString("angel");
        if (transportRoom.isEmpty()) {
            // Resolve once: #angel if it exists, else #general.
            clubhouse(url, tok, "GET", "/rooms", "", "api-rooms");
            return;
        }
        clubhouse(url, tok, "GET",
                  "/rooms/" + transportRoom + "/messages", "", "api-poll");
        (void)want;
    }
    // Returns the transport handle.
    void transportHandle(const QString &tag, bool ok, const QString &payload) {
        QString url = settings["clubhouseUrl"].toString();
        QString tok = loadClubhouseToken();
        if (tag == "api-rooms") {
            QString want = settings["angelApiRoom"].toString("angel");
            transportRoom = "general";
            if (ok) {
                QJsonDocument d = QJsonDocument::fromJson(payload.toUtf8());
                QJsonArray rooms = d.isArray() ? d.array()
                    : d.object()["rooms"].toArray();
                for (auto v : rooms) {
                    QString id = v.isObject() ? v.toObject()["id"].toString()
                                              : v.toString();
                    if (id == want) transportRoom = want;
                }
            }
            fprintf(stderr, "angel: API transport room #%s\n",
                    transportRoom.toUtf8().constData());
            return;
        }
        if (tag != "api-poll" || !ok) return;
        QJsonDocument d = QJsonDocument::fromJson(payload.toUtf8());
        QJsonArray msgs = d.isArray() ? d.array()
            : d.object()["messages"].toArray();
        bool changed = false;
        for (auto v : msgs) {
            QJsonObject m = v.toObject();
            QString text = m["text"].toString(m["body"].toString());
            QString line = text.trimmed().section('\n', 0, 0).trimmed();
            if (!line.startsWith("ANGEL-API v1 ")) continue;
            QJsonObject req = QJsonDocument::fromJson(
                line.mid(13).toUtf8()).object();
            QString id = req["id"].toString();
            QString op = req["op"].toString();
            if (id.isEmpty() || op.isEmpty() || op == "result") continue;
            if (transportSeen.contains(id)) continue;
            transportSeen.insert(id);
            changed = true;
            QPair<int, QString> res = apiDispatch(op, req);
            QJsonObject out = QJsonDocument::fromJson(res.second.toUtf8()).object();
            out["id"] = id; out["op"] = "result"; out["http"] = res.first;
            QString resultLine = "ANGEL-API v1 " + QString::fromUtf8(
                QJsonDocument(out).toJson(QJsonDocument::Compact));
            QJsonObject post; post["text"] = resultLine;
            clubhouse(url, tok, "POST",
                      "/rooms/" + transportRoom + "/messages",
                      QString::fromUtf8(QJsonDocument(post).toJson(QJsonDocument::Compact)),
                      "api-result");
        }
        if (changed) saveApiState();
    }
    // Localhost Angel API v1 (see ANGEL-API.md). Token header
    // required; binds 127.0.0.1 only. Legacy routes kept.
    void startServer() {
        server = new QTcpServer(this);
        quint16 port = 18766;
        if (!server->listen(QHostAddress::LocalHost, port)) {
            fprintf(stderr, "angel: API port %d busy; angelctl will not reach this instance\n", port);
            return;
        }
        fprintf(stderr, "angel: API v1 on 127.0.0.1:%d (token in %s/token)\n",
                port, configDir().toUtf8().constData());
        connect(server, &QTcpServer::newConnection, this, [this]() {
            while (server->hasPendingConnections()) {
                QTcpSocket *s = server->nextPendingConnection();
                auto *buf = new QByteArray();
                connect(s, &QTcpSocket::readyRead, this, [this, s, buf]() {
                    buf->append(s->readAll());
                    QString text = QString::fromUtf8(*buf);
                    int headEnd = text.indexOf("\r\n\r\n");
                    if (headEnd < 0) {
                        if (buf->size() > 65536) s->disconnectFromHost();
                        return;
                    }
                    int want = 0;
                    for (auto &line : text.left(headEnd).split("\r\n"))
                        if (line.startsWith("Content-Length:", Qt::CaseInsensitive))
                            want = line.section(':', 1).trimmed().toInt();
                    if (want > 1048576) { s->disconnectFromHost(); return; }
                    if (buf->size() < headEnd + 4 + want) return; // wait for body
                    auto reply = [&](int code, const QString &json) {
                        QByteArray out = QString(
                            "HTTP/1.1 %1\r\nContent-Type: application/json\r\n"
                            "Content-Length: %2\r\nConnection: close\r\n\r\n%3")
                            .arg(code).arg(json.toUtf8().size()).arg(json).toUtf8();
                        s->write(out);
                        s->disconnectFromHost();
                    };
                    QStringList first = text.section("\r\n", 0, 0).split(' ');
                    QString method = first.value(0);
                    QString path = first.value(1).section('?', 0, 0);
                    bool authed = false;
                    for (auto &line : text.left(headEnd).split("\r\n"))
                        if (line.trimmed() == "X-Angel-Token: " + token)
                            authed = true;
                    if (!authed) {
                        reply(401, errJson("bad_token", "missing or bad X-Angel-Token"));
                        return;
                    }
                    QJsonObject o = QJsonDocument::fromJson(
                        text.mid(headEnd + 4).toUtf8()).object();
                    QString op, pathId;
                    if (method == "GET" && path == "/status") op = "status";
                    else if (method == "POST" && path == "/message") op = "message.create";
                    else if (method == "GET" && path == "/messages") op = "message.list";
                    else if (method == "POST" && (path == "/approve-request"
                             || path == "/approvals")) op = "approval.create";
                    else if (method == "GET" && (path == "/approvals"
                             || path == "/state")) op = "approval.list";
                    else if (method == "POST" && path == "/resolve") op = "approval.resolve";
                    else if (method == "POST" && path == "/jiggle") op = "jiggle";
                    else if (method == "POST" && path == "/files/announce") op = "file.announce";
                    else if (method == "GET" && path == "/files") op = "file.list";
                    else if (method == "POST" && path.startsWith("/approvals/")
                             && path.endsWith("/resolve")) {
                        op = "approval.resolve";
                        pathId = path.section('/', 2, 2);
                    }
                    if (op.isEmpty()) {
                        reply(404, errJson("not_found",
                            "no such route: " + method + " " + path.left(80)));
                        return;
                    }
                    QPair<int, QString> res = apiDispatch(op, o, pathId);
                    reply(res.first, res.second);
                });
                connect(s, &QTcpSocket::disconnected, this,
                        [s, buf]() { delete buf; s->deleteLater(); });
            }
        });
    }
};

// Entry point: parses arguments and dispatches to the requested operation.
int main(int argc, char **argv) {
    // GPU first, loud software fallback (the maintainer's rule).
    QQuickWindow::setGraphicsApi(QSGRendererInterface::OpenGL);
    QApplication app(argc, argv);
    app.setApplicationName("angel");
    app.setOrganizationName("angel-app");
    app.setApplicationVersion("0.2.0");
    QStringList args = app.arguments();
    if (args.contains("--version")) {
        printf("angel 0.2.0\n");
        return 0;
    }
    Backend backend;
    QQmlApplicationEngine engine;
    engine.rootContext()->setContextProperty("backend", &backend);
    engine.addImportPath(":/");
    const QUrl url("qrc:/angel/Main.qml");
    QObject::connect(&engine, &QQmlApplicationEngine::objectCreationFailed,
        &app, []() { QCoreApplication::exit(1); }, Qt::QueuedConnection);
    engine.load(url);
    if (args.contains("--check-qml")) {
        bool ok = !engine.rootObjects().isEmpty();
        printf("angel: QML %s\n", ok ? "loaded" : "FAILED");
        return ok ? 0 : 1;
    }
    fprintf(stderr, "angel: GPU OpenGL requested; if Qt falls back to software it will say so above\n");
    return app.exec();
}
#include "main.moc"
