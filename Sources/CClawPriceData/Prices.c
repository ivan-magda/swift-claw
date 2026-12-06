#include "CClawPriceData.h"

static const uint8_t prices[] = {
#embed "../ClawLLM/Pricing/Prices.json"
};

const uint8_t *claw_price_catalog_bytes(void) {
  return prices;
}

size_t claw_price_catalog_size(void) {
  return sizeof(prices);
}
