#pragma once
#include "Fixture.h"
#include <mach/message.h>

// Synchronous, lab only. Supply the trusted kernel audit token for a
// pre-existing controlled test process. The result never leaves memory here.
AMFixtureReport am_es_observe_fixture(AMTestProcess test, audit_token_t token);
