# Glenway Grocery

A personal iOS grocery list for the Kroger on Glenway Ave (Cincinnati). Every item shows the store's
live price, sale price and aisle, and the list sorts itself into a walking route.

## Features

- **Live Kroger search** with photo, size, regular and sale price, stock level and aisle (official Kroger API).
- **Aisle-sorted list**: bakery and produce first, numbered aisles in order, then meat, dairy and frozen.
  Set an aisle by hand once (swipe right) and the app remembers it.
- **Quick add**: "eggs, 2 milk, bananas" becomes three items, each auto-matched to a Glenway product.
- **AI product suggestions**: the assistant reads what you type ("Diet Coke two liter", "the good greek yogurt"),
  searches Glenway the way Kroger names things, and suggests up to 3 real products under the item. When it's sure,
  the best pick is applied and the others stay as alternatives; otherwise tap the one you want. Works with OpenAI
  or Claude (two short calls per batch of typed items); turn it off in Settings. Without an AI key, typed sizes are
  cleaned up ("two liter" to "2 liter") and Kroger's top results are offered.
- **Barcode scan** an empty box to re-add the exact product.
- **Running total, savings and weekly budget** bar.
- **Price watch**: swipe right on an item and get a notification when it goes on sale. Prices refresh
  each morning in the background, or pull to refresh.
- **Running low?** suggestions learned from past trips (tap Done after shopping to record the trip).
- **AI assistant** (OpenAI by default, Claude optional) that can search Glenway prices and edit your list:
  "plan 4 dinners under $40 and add the ingredients".

## Setup

1. Install XcodeGen and generate the project:
   ```sh
   brew install xcodegen
   xcodegen
   open GlenwayGrocery.xcodeproj
   ```
2. In Xcode, pick your team under Signing, then build to your iPhone (or use your sideload scripts).
3. On the phone, open **Settings** in the app:
   - **Kroger API**: create an app at https://developer.kroger.com (scope `product.compact`) and paste the
     client ID and secret. They're stored in the iOS Keychain.
   - **Your store**: ZIP 45211 is prefilled. Tap *Find stores*; the Glenway Ave store is picked automatically.
   - **Assistant**: paste your OpenAI key (default model `gpt-6.2-astra`), or switch to Claude and paste an
     Anthropic key (default `claude-opus-5-5`).

## Layout

```
GlenwayGrocery/
  App/         app entry, tabs, background price refresh
  Models/      SwiftData models (GroceryItem, AisleMemory, PurchaseRecord), JSONValue
  Kroger/      Kroger API client and response models
  Services/    list operations, aisle sorting, predictions, settings, Keychain
  Assistant/   tool definitions + OpenAI (Responses API) and Claude (Messages API) providers
  Views/       list, product search, barcode scanner, assistant, settings
GlenwayGroceryTests/  decoding, aisle sorting, quick-add parsing, predictions
```

## Notes

- The Kroger API allows 10,000 product calls a day; search results are cached for 3 hours.
- Data stays on the device (SwiftData). Nothing is sent anywhere except Kroger and the AI provider you choose.
- Scraping kroger.com is not used. It may be added later for digital coupons, which the API doesn't expose.
