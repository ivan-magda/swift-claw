#pragma once

#include <stddef.h>
#include <stdint.h>

// The catalog bytes have static storage duration.
const uint8_t * _Nonnull claw_price_catalog_bytes(void);
size_t claw_price_catalog_size(void);
