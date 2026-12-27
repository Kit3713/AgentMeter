#ifndef AGENT_METER_PROCESS_OWNER_H
#define AGENT_METER_PROCESS_OWNER_H

#ifdef _WIN32
#include <windows.h>

// Use the account SID rather than a desktop session number. An SSH login
// can belong to the same user in a different session. Never fall back to
// another owner when token access is denied. GetTokenInformation stores
// User.Sid inside this aligned buffer, so keep it in place while comparing.
typedef struct {
    TOKEN_USER token;
    BYTE storage[SECURITY_MAX_SID_SIZE];
} AMProcessOwner;

static inline BOOL am_process_owner(HANDLE process, AMProcessOwner *owner) {
    HANDLE token = NULL;
    if (!process || !owner || !OpenProcessToken(process, TOKEN_QUERY, &token)) return FALSE;
    DWORD bytes = 0;
    const BOOL read = GetTokenInformation(token, TokenUser, owner, (DWORD)sizeof *owner, &bytes);
    CloseHandle(token);
    return read && bytes >= sizeof(TOKEN_USER) && owner->token.User.Sid &&
           IsValidSid(owner->token.User.Sid);
}

static inline BOOL am_process_owned_by(HANDLE process, const AMProcessOwner *owner) {
    AMProcessOwner candidate;
    return owner && owner->token.User.Sid && IsValidSid(owner->token.User.Sid) &&
           am_process_owner(process, &candidate) &&
           EqualSid(owner->token.User.Sid, candidate.token.User.Sid);
}
#endif
#endif
