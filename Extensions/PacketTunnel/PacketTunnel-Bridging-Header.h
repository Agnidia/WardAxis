//
//  PacketTunnel-Bridging-Header.h
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

// libresolv is public on iOS and tvOS but is not part of the Darwin module. Only
// `SystemResolverReader` uses it.
#include <netinet/in.h>
#include <resolv.h>
