#include "libmpv_bridge.h"

// Provides a compilation unit for SwiftPM C target linking.
int vyro_libmpv_bridge_version(void) {
    return (int)mpv_client_api_version();
}
