# Swift → Wasm spike

Compiles the Mac's `LocalDate` and a port of `Habit.status` (from `src/domain/Habit.ts`) to Wasm in four ways and
checks them against the TS domain in a browser page. Needs Swift 6.4.3 and its Wasm SDK (swiftly), plus binaryen
and brotli.

    spike/swift-wasm/build.sh                       # all variants, or name some: build.sh embedded stdlib
    npx vite build -c spike/swift-wasm/vite.config.ts
    npx vite preview -c spike/swift-wasm/vite.config.ts   # open /?variant=embedded

Variants: `foundation` (the Mac's LocalDate.swift as is, Codable), `essentials` (same with FoundationEssentials),
`stdlib` (Foundation-free LocalDate, hand-written JSON) and `embedded` (the same sources in Embedded Swift).
