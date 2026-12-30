#include "testprofile.h"

#include <QtCore/QCoreApplication>
#include <QtCore/QDirListing>
#include <QtCore/QFile>
#include <QtCore/QFileInfo>
#include <QtCore/QSettings>
#include <QtCore/QThread>

#ifdef Q_OS_WIN
#  include <qt_windows.h>
#  include <aclapi.h>
#else
#  include <cerrno>
#  include <sys/stat.h>
#  include <unistd.h>
#endif

namespace {
#ifdef Q_OS_WIN
// Qt permission bits alone cannot distinguish inherited Windows ACLs. The
// profile may be accessible to this account, local administrators and SYSTEM.
bool privateDirectory(const QString &path)
{
    HANDLE token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return false;
    DWORD size = 0;
    GetTokenInformation(token, TokenUser, nullptr, 0, &size);
    QByteArray storage(size, 0);
    const bool read = size && GetTokenInformation(token, TokenUser, storage.data(), size, &size);
    CloseHandle(token);
    if (!read) return false;
    const auto user = reinterpret_cast<TOKEN_USER *>(storage.data())->User.Sid;
    if (!IsValidSid(user)) return false;
    auto name = QDir::toNativeSeparators(path).toStdWString();
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    PACL permissions = nullptr;
    PSID owner = nullptr;
    if (GetNamedSecurityInfoW(name.data(), SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
                              &owner, nullptr, &permissions, nullptr, &descriptor) != ERROR_SUCCESS) return false;
    bool ok = owner && (EqualSid(owner, user) || IsWellKnownSid(owner, WinBuiltinAdministratorsSid))
        && permissions && IsValidAcl(permissions);
    for (DWORD i = 0; ok && i < permissions->AceCount; ++i) {
        LPVOID entry = nullptr;
        if (!GetAce(permissions, i, &entry)) { ok = false; break; }
        const auto ace = static_cast<ACCESS_ALLOWED_ACE *>(entry);
        if (ace->Header.AceType == ACCESS_DENIED_ACE_TYPE) continue;
        if (ace->Header.AceType != ACCESS_ALLOWED_ACE_TYPE) { ok = false; break; }
        auto *sid = &ace->SidStart;
        // Python's mkdir(0700) grants OW (Owner Rights), distinct from CO
        // (Creator Owner). The directory owner was independently checked above.
        ok = IsValidSid(sid) && (EqualSid(user, sid) || IsWellKnownSid(sid, WinLocalSystemSid)
            || IsWellKnownSid(sid, WinBuiltinAdministratorsSid) || IsWellKnownSid(sid, WinCreatorOwnerSid)
            || IsWellKnownSid(sid, WinCreatorOwnerRightsSid));
    }
    LocalFree(descriptor);
    return ok;
}
bool ordinary(const QFileInfo &file, bool *changed = nullptr)
{
    const auto name = QDir::toNativeSeparators(file.filePath()).toStdWString();
    const auto attributes = GetFileAttributesW(name.c_str());
    if (attributes == INVALID_FILE_ATTRIBUTES) {
        const auto error = GetLastError();
        if (changed) *changed = error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND
            || error == ERROR_DELETE_PENDING;
        return false;
    }
    return !(attributes & FILE_ATTRIBUTE_REPARSE_POINT) && !file.isShortcut() && (file.isFile() || file.isDir());
}
#else
bool privateDirectory(const QString &path)
{
    struct stat info{};
    return ::lstat(QFile::encodeName(path).constData(), &info) == 0 && S_ISDIR(info.st_mode)
        && info.st_uid == ::geteuid() && (info.st_mode & 0077) == 0;
}
bool ordinary(const QFileInfo &file, bool *changed = nullptr)
{
    struct stat info{};
    const auto path = QFile::encodeName(file.filePath());
    if (::lstat(path.constData(), &info) != 0) {
        if (changed) *changed = errno == ENOENT;
        return false;
    }
    // On macOS an atomic replacement can report the old, already unlinked
    // inode. A second lookup could see the new file and hide the change.
    if (changed) *changed = S_ISREG(info.st_mode) && info.st_nlink == 0;
    return S_ISDIR(info.st_mode) || (S_ISREG(info.st_mode) && info.st_nlink == 1);
}
#endif

bool disposable(const QString &path, bool interactive, bool &changed)
{
    if (path.isEmpty() || !QDir::isAbsolutePath(path) || path.startsWith(':') || path.startsWith("//")) return false;
#ifdef Q_OS_WIN
    if (path.size() < 4 || path.mid(1, 2) != ":/" || !path.at(0).isLetter()) return false;
    const auto drive = QDir::toNativeSeparators(path.left(3)).toStdWString();
    if (GetDriveTypeW(drive.c_str()) != DRIVE_FIXED) return false;
    // Check each path component before descending through it. A junction
    // can lead off the local drive even with an ordinary drive-letter path.
    for (auto slash = path.indexOf('/', 3); slash >= 0; slash = path.indexOf('/', slash + 1)) {
        if (!ordinary(QFileInfo(path.left(slash)))) return false;
    }
#endif
    const QFileInfo directory(path);
    if (!ordinary(directory) || !directory.isDir() || directory.isRoot()) return false;
    const QFileInfo marker(path + "/.agentmeter-test");
    if (!ordinary(marker) || !marker.isFile() || marker.size() != 0) return false;
    if (interactive && !privateDirectory(path)) return false;
    // A fixture is intentionally limited to disposable test trees. Reject
    // redirected sources and settings before following any child directory.
    QStringList pending = {path};
    while (!pending.isEmpty()) {
        const QDirListing entries(pending.takeLast(), QDirListing::IteratorFlag::IncludeHidden);
        for (const auto &entry : entries) {
            const auto current = entry.fileInfo();
            if (!ordinary(current, &changed)) return false;
            if (current.isDir()) pending.append(current.filePath());
        }
    }
    return true;
}
}

bool TestProfile::initialize(bool interactive)
{
    if (!qEnvironmentVariableIsSet("AGENTMETER_TEST_HOME")) {
#ifdef Q_OS_WIN
        // An empty variable in a Windows process environment block may be
        // absent from the C runtime's view. It is still a failed override.
        SetLastError(ERROR_SUCCESS);
        return GetEnvironmentVariableW(L"AGENTMETER_TEST_HOME", nullptr, 0) == 0
            && GetLastError() == ERROR_ENVVAR_NOT_FOUND;
#else
        return true;
#endif
    }
    const auto raw = QDir::fromNativeSeparators(qEnvironmentVariable("AGENTMETER_TEST_HOME"));
    if (raw.split('/').contains("..")) return false;
    // A concurrent timer can publish its staged file between directory
    // enumeration and inspection. Restart the entire validation on a vanished
    // entry. Never skip an entry, relax a check, or repeat a dispatched command.
    const auto path = QDir::cleanPath(raw);
    for (int attempt = 0; ; ++attempt) {
        bool changed = false;
        if (disposable(path, interactive, changed)) break;
        if (!changed || attempt >= 3) return false;
        QThread::msleep(1u << attempt);
    }
    root = QFileInfo(raw).canonicalFilePath();
    if (root.isEmpty()) return false;
    dashboard = interactive;
    for (const auto *variable : {"CODEX_HOME", "CLAUDE_CONFIG_DIR"})
        if (qEnvironmentVariableIsSet(variable) && !qunsetenv(variable)) return false;
    QCoreApplication::setOrganizationName("AgentMeterTest");
    QCoreApplication::setApplicationName("AgentMeterDesktopTest");
    QSettings::setDefaultFormat(QSettings::IniFormat);
    for (const auto scope : {QSettings::UserScope, QSettings::SystemScope})
        QSettings::setPath(QSettings::IniFormat, scope, data() + "/settings");
    return true;
}

bool TestProfile::allowCommand(const QStringList &args)
{
    if (!active()) return true;
    // Preserve the shared engine's offline fixtures, including local policy
    // tests and stdin quota receipts. No SSH or external provider probes.
    if (args.contains("--help") || args.value(0) == "help") return true;
    auto query = args;
    query.removeAll("--json");
    const auto verb = query.value(0);
    if (verb == "fleet" || verb == "phone" || verb == "machines" || verb == "local" || verb == "report")
        return false;
    if (verb == "accounts" && QStringList{"add","remove","link","unlink"}.contains(query.value(1))) return false;
    for (const auto &arg : query)
        if (QStringList{"--report","--machines","--folder","--file","--claude-connection"}.contains(arg.section('=',0,0)))
            return false;
    if (verb == "manage") {
        const auto action = query.value(1);
        if (action == "sync" || action == "serve" || action == "approve-update") return false;
        if (QStringList{"preview","status","apply","recover"}.contains(action) && query.value(2) != "@local")
            return false;
        if (action == "preview" && !QStringList{"interval","suspend","resume"}.contains(query.value(3)))
            return false;
    }
    return true;
}
