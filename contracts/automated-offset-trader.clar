;; Automated Offset Trader
;; Executes carbon credit trades automatically with dynamic pricing and portfolio optimization

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-unauthorized (err u401))
(define-constant err-not-found (err u404))
(define-constant err-invalid-amount (err u400))
(define-constant err-insufficient-balance (err u402))
(define-constant err-order-exists (err u409))
(define-constant err-market-closed (err u410))
(define-constant err-price-mismatch (err u411))

;; Data Variables
(define-data-var trading-fee-percentage uint u1) ;; 1% trading fee
(define-data-var market-active bool true)
(define-data-var total-trades uint u0)
(define-data-var total-volume uint u0)
(define-data-var price-oracle-address principal tx-sender)

;; Data Maps
(define-map buy-orders uint {
    buyer: principal,
    credits-requested: uint,
    max-price-per-credit: uint,
    project-type-preference: (string-ascii 30), ;; "any", "reforestation", "renewable-energy"
    co-benefits-required: bool,
    order-status: (string-ascii 20), ;; "active", "partially-filled", "completed", "cancelled"
    created-at: uint,
    expires-at: uint
})

(define-map sell-orders uint {
    seller: principal,
    project-id: uint,
    credit-batch: uint,
    credits-available: uint,
    min-price-per-credit: uint,
    order-status: (string-ascii 20), ;; "active", "partially-filled", "completed", "cancelled"
    created-at: uint,
    expires-at: uint
})

(define-map trade-executions uint {
    buy-order-id: uint,
    sell-order-id: uint,
    buyer: principal,
    seller: principal,
    project-id: uint,
    credits-traded: uint,
    price-per-credit: uint,
    total-amount: uint,
    trading-fee: uint,
    executed-at: uint,
    settlement-status: (string-ascii 20) ;; "pending", "completed", "failed"
})

(define-map market-prices (string-ascii 30) {
    current-price: uint, ;; Price per credit in micro-STX
    price-change-24h: int, ;; Price change percentage * 100
    volume-24h: uint,
    last-updated: uint,
    volatility-index: uint ;; 0-100 volatility measure
})

(define-map trading-portfolios principal {
    total-credits-owned: uint,
    total-spent: uint,
    average-cost-basis: uint,
    diversification-score: uint, ;; 0-100 based on project type distribution
    last-trade-date: uint,
    auto-trading-enabled: bool
})

(define-map auto-trading-strategies principal {
    strategy-type: (string-ascii 30), ;; "dca", "momentum", "value", "carbon-neutral"
    budget-per-period: uint,
    max-price-threshold: uint,
    min-quality-score: uint,
    rebalance-frequency: uint, ;; in blocks
    last-execution: uint,
    active: bool
})

;; ID counters
(define-data-var next-buy-order-id uint u1)
(define-data-var next-sell-order-id uint u1)
(define-data-var next-trade-id uint u1)

;; Read-only functions
(define-read-only (get-buy-order (order-id uint))
    (map-get? buy-orders order-id)
)

(define-read-only (get-sell-order (order-id uint))
    (map-get? sell-orders order-id)
)

(define-read-only (get-trade-execution (trade-id uint))
    (map-get? trade-executions trade-id)
)

(define-read-only (get-market-price (project-type (string-ascii 30)))
    (map-get? market-prices project-type)
)

(define-read-only (get-trading-portfolio (trader principal))
    (map-get? trading-portfolios trader)
)

(define-read-only (get-auto-trading-strategy (trader principal))
    (map-get? auto-trading-strategies trader)
)

(define-read-only (get-market-stats)
    {
        trading-fee-percentage: (var-get trading-fee-percentage),
        market-active: (var-get market-active),
        total-trades: (var-get total-trades),
        total-volume: (var-get total-volume),
        next-buy-order-id: (var-get next-buy-order-id),
        next-sell-order-id: (var-get next-sell-order-id)
    }
)

(define-read-only (calculate-trading-fee (trade-amount uint))
    (/ (* trade-amount (var-get trading-fee-percentage)) u100)
)

(define-read-only (get-order-book-depth (project-type (string-ascii 30)) (price-range uint))
    ;; Simplified order book depth calculation
    (match (map-get? market-prices project-type)
        market-info (let (
            (current-price (get current-price market-info))
            (bid-floor (if (> current-price price-range) (- current-price price-range) u0))
            (ask-ceiling (+ current-price price-range))
        )
        {
            current-price: current-price,
            bid-floor: bid-floor,
            ask-ceiling: ask-ceiling,
            spread: (* (/ price-range current-price) u10000), ;; spread in basis points
            liquidity-score: (get volume-24h market-info)
        })
        {
            current-price: u0,
            bid-floor: u0,
            ask-ceiling: u0,
            spread: u0,
            liquidity-score: u0
        }
    )
)

;; Public functions
(define-public (create-buy-order
    (credits-requested uint)
    (max-price-per-credit uint)
    (project-type-preference (string-ascii 30))
    (co-benefits-required bool)
    (duration-blocks uint))
    (let ((order-id (var-get next-buy-order-id))
          (order-data {
            buyer: tx-sender,
            credits-requested: credits-requested,
            max-price-per-credit: max-price-per-credit,
            project-type-preference: project-type-preference,
            co-benefits-required: co-benefits-required,
            order-status: "active",
            created-at: stacks-block-height,
            expires-at: (+ stacks-block-height duration-blocks)
          }))
    (asserts! (var-get market-active) err-market-closed)
    (asserts! (> credits-requested u0) err-invalid-amount)
    (asserts! (> max-price-per-credit u0) err-invalid-amount)
    
    (map-set buy-orders order-id order-data)
    (var-set next-buy-order-id (+ order-id u1))
    
    ;; Initialize portfolio if first order
    (if (is-none (map-get? trading-portfolios tx-sender))
        (map-set trading-portfolios tx-sender {
            total-credits-owned: u0,
            total-spent: u0,
            average-cost-basis: u0,
            diversification-score: u0,
            last-trade-date: u0,
            auto-trading-enabled: false
        })
        true)
    
    (print {action: "buy-order-created", order-id: order-id, buyer: tx-sender, credits: credits-requested})
    (ok order-id))
)

(define-public (create-sell-order
    (project-id uint)
    (credit-batch uint)
    (credits-available uint)
    (min-price-per-credit uint)
    (duration-blocks uint))
    (let ((order-id (var-get next-sell-order-id))
          (order-data {
            seller: tx-sender,
            project-id: project-id,
            credit-batch: credit-batch,
            credits-available: credits-available,
            min-price-per-credit: min-price-per-credit,
            order-status: "active",
            created-at: stacks-block-height,
            expires-at: (+ stacks-block-height duration-blocks)
          }))
    (asserts! (var-get market-active) err-market-closed)
    (asserts! (> credits-available u0) err-invalid-amount)
    (asserts! (> min-price-per-credit u0) err-invalid-amount)
    
    (map-set sell-orders order-id order-data)
    (var-set next-sell-order-id (+ order-id u1))
    
    (print {action: "sell-order-created", order-id: order-id, seller: tx-sender, credits: credits-available})
    (ok order-id))
)

(define-public (execute-trade
    (buy-order-id uint)
    (sell-order-id uint)
    (credits-to-trade uint)
    (agreed-price-per-credit uint))
    (let ((buy-order (unwrap! (map-get? buy-orders buy-order-id) err-not-found))
          (sell-order (unwrap! (map-get? sell-orders sell-order-id) err-not-found))
          (trade-id (var-get next-trade-id))
          (total-amount (* credits-to-trade agreed-price-per-credit))
          (trading-fee (calculate-trading-fee total-amount))
          (net-amount (- total-amount trading-fee)))
    
    ;; Validate trade conditions
    (asserts! (var-get market-active) err-market-closed)
    (asserts! (is-eq (get order-status buy-order) "active") err-invalid-amount)
    (asserts! (is-eq (get order-status sell-order) "active") err-invalid-amount)
    (asserts! (<= agreed-price-per-credit (get max-price-per-credit buy-order)) err-price-mismatch)
    (asserts! (>= agreed-price-per-credit (get min-price-per-credit sell-order)) err-price-mismatch)
    (asserts! (<= credits-to-trade (get credits-requested buy-order)) err-invalid-amount)
    (asserts! (<= credits-to-trade (get credits-available sell-order)) err-invalid-amount)
    
    ;; Record trade execution
    (map-set trade-executions trade-id {
        buy-order-id: buy-order-id,
        sell-order-id: sell-order-id,
        buyer: (get buyer buy-order),
        seller: (get seller sell-order),
        project-id: (get project-id sell-order),
        credits-traded: credits-to-trade,
        price-per-credit: agreed-price-per-credit,
        total-amount: total-amount,
        trading-fee: trading-fee,
        executed-at: stacks-block-height,
        settlement-status: "completed"
    })
    
    ;; Update order statuses
    (let ((remaining-buy-credits (- (get credits-requested buy-order) credits-to-trade))
          (remaining-sell-credits (- (get credits-available sell-order) credits-to-trade)))
        
        (map-set buy-orders buy-order-id
            (merge buy-order {
                credits-requested: remaining-buy-credits,
                order-status: (if (is-eq remaining-buy-credits u0) "completed" "partially-filled")
            }))
        
        (map-set sell-orders sell-order-id
            (merge sell-order {
                credits-available: remaining-sell-credits,
                order-status: (if (is-eq remaining-sell-credits u0) "completed" "partially-filled")
            })))
    
    ;; Update trading portfolios
    (unwrap! (update-buyer-portfolio (get buyer buy-order) credits-to-trade agreed-price-per-credit) (err u0))
    
    ;; Update market statistics
    (var-set next-trade-id (+ trade-id u1))
    (var-set total-trades (+ (var-get total-trades) u1))
    (var-set total-volume (+ (var-get total-volume) total-amount))
    
    ;; Simulate STX transfers (print for testnet)
    (print {action: "trade-executed", trade-id: trade-id, buyer: (get buyer buy-order), 
           seller: (get seller sell-order), credits: credits-to-trade, price: agreed-price-per-credit})
    
    (ok trade-id))
)

(define-public (update-buyer-portfolio (buyer principal) (credits uint) (price uint))
    (let ((portfolio (default-to {
            total-credits-owned: u0,
            total-spent: u0,
            average-cost-basis: u0,
            diversification-score: u50,
            last-trade-date: u0,
            auto-trading-enabled: false
          } (map-get? trading-portfolios buyer)))
          (new-total-credits (+ (get total-credits-owned portfolio) credits))
          (new-total-spent (+ (get total-spent portfolio) (* credits price)))
          (new-avg-cost (if (> new-total-credits u0) (/ new-total-spent new-total-credits) u0)))
    
    (map-set trading-portfolios buyer
        (merge portfolio {
            total-credits-owned: new-total-credits,
            total-spent: new-total-spent,
            average-cost-basis: new-avg-cost,
            last-trade-date: stacks-block-height
        }))
    
    (ok true))
)

(define-public (update-market-price
    (project-type (string-ascii 30))
    (new-price uint)
    (price-change uint)
    (volume uint))
    (let ((price-data {
            current-price: new-price,
            price-change-24h: (to-int price-change),
            volume-24h: volume,
            last-updated: stacks-block-height,
            volatility-index: (if (> (/ (* price-change u100) new-price) u100) u100 (/ (* price-change u100) new-price))
          }))
    (asserts! (is-eq tx-sender (var-get price-oracle-address)) err-unauthorized)
    (asserts! (> new-price u0) err-invalid-amount)
    
    (map-set market-prices project-type price-data)
    (ok true))
)

(define-public (setup-auto-trading-strategy
    (strategy-type (string-ascii 30))
    (budget-per-period uint)
    (max-price-threshold uint)
    (min-quality-score uint)
    (rebalance-frequency uint))
    (let ((strategy-data {
            strategy-type: strategy-type,
            budget-per-period: budget-per-period,
            max-price-threshold: max-price-threshold,
            min-quality-score: min-quality-score,
            rebalance-frequency: rebalance-frequency,
            last-execution: stacks-block-height,
            active: true
          }))
    (asserts! (> budget-per-period u0) err-invalid-amount)
    (asserts! (> max-price-threshold u0) err-invalid-amount)
    
    (map-set auto-trading-strategies tx-sender strategy-data)
    
    ;; Enable auto-trading in portfolio
    (match (map-get? trading-portfolios tx-sender)
        portfolio (map-set trading-portfolios tx-sender
            (merge portfolio {auto-trading-enabled: true}))
        false)
    
    (ok true))
)

(define-public (execute-auto-strategy (trader principal))
    (let ((strategy (unwrap! (map-get? auto-trading-strategies trader) err-not-found))
          (portfolio (unwrap! (map-get? trading-portfolios trader) err-not-found)))
    
    (asserts! (get active strategy) err-market-closed)
    (asserts! (get auto-trading-enabled portfolio) err-unauthorized)
    (asserts! (>= (- stacks-block-height (get last-execution strategy)) 
                 (get rebalance-frequency strategy)) err-invalid-amount)
    
    ;; Update last execution time
    (map-set auto-trading-strategies trader
        (merge strategy {last-execution: stacks-block-height}))
    
    ;; Execute strategy based on type
    (if (is-eq (get strategy-type strategy) "dca")
        (execute-dca-strategy trader strategy)
        (if (is-eq (get strategy-type strategy) "carbon-neutral")
            (execute-carbon-neutral-strategy trader strategy)
            (ok false))))
)

(define-public (execute-dca-strategy (trader principal) (strategy (tuple (strategy-type (string-ascii 30)) (budget-per-period uint) (max-price-threshold uint) (min-quality-score uint) (rebalance-frequency uint) (last-execution uint) (active bool))))
    ;; Dollar-cost averaging strategy implementation
    (let ((budget (get budget-per-period strategy))
          (max-price (get max-price-threshold strategy)))
    
    ;; Create buy order with DCA parameters
    (unwrap! (create-buy-order 
        (/ budget max-price) ;; Credits to buy based on budget and max price
        max-price
        "any"
        false
        u1000) ;; 1000 blocks duration
        (err u0))
    
    (print {action: "dca-executed", trader: trader, budget: budget})
    (ok true))
)

(define-public (execute-carbon-neutral-strategy (trader principal) (strategy (tuple (strategy-type (string-ascii 30)) (budget-per-period uint) (max-price-threshold uint) (min-quality-score uint) (rebalance-frequency uint) (last-execution uint) (active bool))))
    ;; Carbon neutral strategy - buy credits to offset emissions
    (let ((budget (get budget-per-period strategy))
          (max-price (get max-price-threshold strategy)))
    
    (unwrap! (create-buy-order
        (/ budget max-price)
        max-price
        "reforestation" ;; Prefer nature-based solutions
        true ;; Require co-benefits
        u2000) ;; Longer duration for carbon neutral orders
        (err u0))
    
    (print {action: "carbon-neutral-executed", trader: trader, budget: budget})
    (ok true))
)

(define-public (cancel-order (order-id uint) (order-type (string-ascii 10)))
    (if (is-eq order-type "buy")
        (let ((order (unwrap! (map-get? buy-orders order-id) err-not-found)))
            (asserts! (is-eq tx-sender (get buyer order)) err-unauthorized)
            (map-set buy-orders order-id (merge order {order-status: "cancelled"}))
            (ok true))
        (let ((order (unwrap! (map-get? sell-orders order-id) err-not-found)))
            (asserts! (is-eq tx-sender (get seller order)) err-unauthorized)
            (map-set sell-orders order-id (merge order {order-status: "cancelled"}))
            (ok true)))
)

(define-public (update-trading-fee (new-fee uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
        (asserts! (<= new-fee u5) err-invalid-amount) ;; Max 5% fee
        (var-set trading-fee-percentage new-fee)
        (ok true))
)

(define-public (toggle-market (active bool))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
        (var-set market-active active)
        (ok true))
)

;; title: automated-offset-trader
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

