;; Price Oracle Smart Contract
;; Serves as the primary interface for price queries and feed management

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u200))
(define-constant ERR_INSUFFICIENT_PAYMENT (err u201))
(define-constant ERR_INVALID_SUBSCRIPTION (err u202))
(define-constant ERR_SUBSCRIPTION_EXPIRED (err u203))
(define-constant ERR_INVALID_ASSET (err u204))
(define-constant ERR_FEED_INACTIVE (err u205))
(define-constant ERR_RATE_LIMIT_EXCEEDED (err u206))
(define-constant ERR_INVALID_PARAMETERS (err u207))
(define-constant MIN_SUBSCRIPTION_PERIOD u144) ;; ~24 hours in blocks
(define-constant MAX_SUBSCRIPTION_PERIOD u4320) ;; ~30 days in blocks
(define-constant BASE_ORACLE_FEE u500)
(define-constant PREMIUM_MULTIPLIER u2)
(define-constant MAX_QUERIES_PER_BLOCK u100)

;; Data Variables
(define-data-var contract-owner principal CONTRACT_OWNER)
(define-data-var oracle-fee uint BASE_ORACLE_FEE)
(define-data-var total-subscriptions uint u0)
(define-data-var total-queries uint u0)
(define-data-var emergency-pause bool false)

;; Data Maps
(define-map price-feed-subscriptions
    { subscriber: principal, asset: (string-ascii 32) }
    {
        active: bool,
        subscription-start: uint,
        subscription-end: uint,
        queries-used: uint,
        max-queries: uint,
        fee-paid: uint,
        subscription-type: (string-ascii 16)
    })

(define-map supported-assets
    (string-ascii 32)
    {
        active: bool,
        base-fee: uint,
        premium-fee: uint,
        update-frequency: uint,
        min-confidence: uint,
        total-subscribers: uint
    })

(define-map oracle-permissions
    principal
    {
        can-read: bool,
        can-subscribe: bool,
        is-premium: bool,
        reputation-score: uint,
        total-queries: uint
    })

(define-map query-rate-limits
    { user: principal, block: uint }
    {
        queries-count: uint,
        last-query-time: uint
    })

(define-map price-feed-history
    { asset: (string-ascii 32), block: uint }
    {
        price: uint,
        confidence: uint,
        subscribers-notified: uint,
        update-source: (string-ascii 32)
    })

(define-map subscription-payments
    { subscriber: principal, payment-id: uint }
    {
        amount: uint,
        asset: (string-ascii 32),
        block-height: uint,
        subscription-period: uint
    })

;; Revenue tracking
(define-map revenue-stats
    (string-ascii 32)
    {
        total-collected: uint,
        total-subscriptions: uint,
        average-subscription-length: uint,
        last-revenue-block: uint
    })

;; Read-only functions
(define-read-only (get-contract-owner)
    (var-get contract-owner))

(define-read-only (get-oracle-fee)
    (var-get oracle-fee))

(define-read-only (is-emergency-paused)
    (var-get emergency-pause))

(define-read-only (get-subscription-details (subscriber principal) (asset (string-ascii 32)))
    (map-get? price-feed-subscriptions { subscriber: subscriber, asset: asset }))

(define-read-only (is-subscription-active (subscriber principal) (asset (string-ascii 32)))
    (match (get-subscription-details subscriber asset)
        subscription-data
            (and 
                (get active subscription-data)
                (>= (get subscription-end subscription-data) block-height))
        false))

(define-read-only (get-asset-info (asset (string-ascii 32)))
    (map-get? supported-assets asset))

(define-read-only (is-asset-supported (asset (string-ascii 32)))
    (match (get-asset-info asset)
        asset-data (get active asset-data)
        false))

(define-read-only (get-user-permissions (user principal))
    (match (map-get? oracle-permissions user)
        permissions permissions
        { can-read: false, can-subscribe: true, is-premium: false, reputation-score: u0, total-queries: u0 }))

(define-read-only (get-query-rate-limit (user principal))
    (match (map-get? query-rate-limits { user: user, block: block-height })
        rate-data (get queries-count rate-data)
        u0))

(define-read-only (calculate-subscription-fee (asset (string-ascii 32)) (period uint) (is-premium bool))
    (match (get-asset-info asset)
        asset-data
            (let
                (
                    (base-fee (if is-premium 
                        (get premium-fee asset-data) 
                        (get base-fee asset-data)))
                    (period-multiplier (/ period MIN_SUBSCRIPTION_PERIOD))
                )
                (* base-fee period-multiplier))
        u0))

(define-read-only (get-price-feed-history (asset (string-ascii 32)) (block uint))
    (map-get? price-feed-history { asset: asset, block: block }))

(define-read-only (get-revenue-stats (asset (string-ascii 32)))
    (match (map-get? revenue-stats asset)
        stats stats
        { total-collected: u0, total-subscriptions: u0, average-subscription-length: u0, last-revenue-block: u0 }))

;; Administrative functions
(define-public (set-contract-owner (new-owner principal))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
        (ok (var-set contract-owner new-owner))))

(define-public (set-oracle-fee (new-fee uint))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
        (ok (var-set oracle-fee new-fee))))

(define-public (toggle-emergency-pause)
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
        (ok (var-set emergency-pause (not (var-get emergency-pause))))))

(define-public (add-supported-asset (asset (string-ascii 32)) (base-fee uint) (premium-fee uint) (update-frequency uint))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
        (ok (map-set supported-assets asset
            {
                active: true,
                base-fee: base-fee,
                premium-fee: premium-fee,
                update-frequency: update-frequency,
                min-confidence: u80,
                total-subscribers: u0
            }))))

(define-public (update-asset-fees (asset (string-ascii 32)) (new-base-fee uint) (new-premium-fee uint))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
        (match (get-asset-info asset)
            asset-data
                (ok (map-set supported-assets asset
                    (merge asset-data { base-fee: new-base-fee, premium-fee: new-premium-fee })))
            ERR_INVALID_ASSET)))

(define-public (set-user-permissions (user principal) (can-read bool) (can-subscribe bool) (is-premium bool))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
        (let
            (
                (current-permissions (get-user-permissions user))
                (current-queries (get total-queries current-permissions))
                (current-reputation (get reputation-score current-permissions))
            )
            (ok (map-set oracle-permissions user
                {
                    can-read: can-read,
                    can-subscribe: can-subscribe,
                    is-premium: is-premium,
                    reputation-score: current-reputation,
                    total-queries: current-queries
                })))))

;; Core functionality
(define-public (subscribe-to-feed (asset (string-ascii 32)) (subscription-period uint) (max-queries uint))
    (let
        (
            (subscriber tx-sender)
            (current-block block-height)
            (subscription-end (+ current-block subscription-period))
            (user-permissions (get-user-permissions subscriber))
            (is-premium (get is-premium user-permissions))
            (subscription-fee (calculate-subscription-fee asset subscription-period is-premium))
        )
        (asserts! (not (var-get emergency-pause)) ERR_FEED_INACTIVE)
        (asserts! (get can-subscribe user-permissions) ERR_UNAUTHORIZED)
        (asserts! (is-asset-supported asset) ERR_INVALID_ASSET)
        (asserts! (and (>= subscription-period MIN_SUBSCRIPTION_PERIOD) 
                      (<= subscription-period MAX_SUBSCRIPTION_PERIOD)) ERR_INVALID_PARAMETERS)
        
        ;; Process payment (simplified - in real implementation would use STX transfer)
        (asserts! (>= subscription-fee BASE_ORACLE_FEE) ERR_INSUFFICIENT_PAYMENT)
        
        ;; Create subscription
        (map-set price-feed-subscriptions { subscriber: subscriber, asset: asset }
            {
                active: true,
                subscription-start: current-block,
                subscription-end: subscription-end,
                queries-used: u0,
                max-queries: max-queries,
                fee-paid: subscription-fee,
                subscription-type: (if is-premium "premium" "basic")
            })
        
        ;; Update asset subscriber count
        (match (get-asset-info asset)
            asset-data
                (map-set supported-assets asset
                    (merge asset-data { total-subscribers: (+ (get total-subscribers asset-data) u1) }))
            false)
        
        ;; Record payment
        (map-set subscription-payments { subscriber: subscriber, payment-id: (var-get total-subscriptions) }
            {
                amount: subscription-fee,
                asset: asset,
                block-height: current-block,
                subscription-period: subscription-period
            })
        
        ;; Update revenue stats
        (update-revenue-stats asset subscription-fee subscription-period)
        
        ;; Update totals
        (var-set total-subscriptions (+ (var-get total-subscriptions) u1))
        (ok true)))

(define-public (get-current-price (asset (string-ascii 32)))
    (let
        (
            (user tx-sender)
            (current-block block-height)
        )
        (asserts! (not (var-get emergency-pause)) ERR_FEED_INACTIVE)
        (asserts! (is-subscription-active user asset) ERR_SUBSCRIPTION_EXPIRED)
        (asserts! (< (get-query-rate-limit user) MAX_QUERIES_PER_BLOCK) ERR_RATE_LIMIT_EXCEEDED)
        
        ;; Update query rate limit
        (update-query-count user current-block)
        
        ;; Update subscription query usage
        (update-subscription-queries user asset)
        
        ;; Get price from external data aggregator (simplified implementation)
        (let
            (
                (mock-price u50000) ;; In real implementation, this would call the data-aggregator contract
                (confidence u95)
            )
            ;; Record the price query
            (map-set price-feed-history { asset: asset, block: current-block }
                {
                    price: mock-price,
                    confidence: confidence,
                    subscribers-notified: u1,
                    update-source: "oracle-query"
                })
            
            ;; Update user statistics
            (update-user-query-stats user)
            
            ;; Update global query count
            (var-set total-queries (+ (var-get total-queries) u1))
            (ok mock-price))))

(define-public (update-price-feed (asset (string-ascii 32)) (new-price uint) (confidence uint))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
        (asserts! (is-asset-supported asset) ERR_INVALID_ASSET)
        (asserts! (>= confidence u50) ERR_INVALID_PARAMETERS) ;; Minimum 50% confidence
        
        ;; Update price feed history
        (map-set price-feed-history { asset: asset, block: block-height }
            {
                price: new-price,
                confidence: confidence,
                subscribers-notified: u0,
                update-source: "manual-update"
            })
        (ok true)))

(define-public (cancel-subscription (asset (string-ascii 32)))
    (let
        (
            (subscriber tx-sender)
        )
        (match (get-subscription-details subscriber asset)
            subscription-data
                (begin
                    ;; Deactivate subscription
                    (map-set price-feed-subscriptions { subscriber: subscriber, asset: asset }
                        (merge subscription-data { active: false }))
                    
                    ;; Update asset subscriber count
                    (match (get-asset-info asset)
                        asset-data
                            (map-set supported-assets asset
                                (merge asset-data { total-subscribers: (- (get total-subscribers asset-data) u1) }))
                        false)
                    (ok true))
            ERR_INVALID_SUBSCRIPTION)))

;; Helper functions
(define-private (update-query-count (user principal) (current-block uint))
    (let
        (
            (current-count (get-query-rate-limit user))
        )
        (map-set query-rate-limits { user: user, block: current-block }
            {
                queries-count: (+ current-count u1),
                last-query-time: (unwrap-panic (get-block-info? time current-block))
            })))

(define-private (update-subscription-queries (subscriber principal) (asset (string-ascii 32)))
    (match (get-subscription-details subscriber asset)
        subscription-data
            (map-set price-feed-subscriptions { subscriber: subscriber, asset: asset }
                (merge subscription-data { queries-used: (+ (get queries-used subscription-data) u1) }))
        false))

(define-private (update-user-query-stats (user principal))
    (let
        (
            (current-permissions (get-user-permissions user))
            (current-total (get total-queries current-permissions))
        )
        (map-set oracle-permissions user
            (merge current-permissions { total-queries: (+ current-total u1) }))))

(define-private (update-revenue-stats (asset (string-ascii 32)) (fee uint) (period uint))
    (let
        (
            (current-stats (get-revenue-stats asset))
            (new-total-collected (+ (get total-collected current-stats) fee))
            (new-total-subs (+ (get total-subscriptions current-stats) u1))
            (new-avg-length (/ (+ (* (get average-subscription-length current-stats) (get total-subscriptions current-stats)) period) new-total-subs))
        )
        (map-set revenue-stats asset
            {
                total-collected: new-total-collected,
                total-subscriptions: new-total-subs,
                average-subscription-length: new-avg-length,
                last-revenue-block: block-height
            })))

;; Advanced features
(define-public (batch-update-prices (price-data (list 10 { asset: (string-ascii 32), price: uint, confidence: uint })))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
        (ok (map update-single-price price-data))))

(define-private (update-single-price (price-info { asset: (string-ascii 32), price: uint, confidence: uint }))
    (update-price-feed 
        (get asset price-info) 
        (get price price-info) 
        (get confidence price-info)))

;; Query subscription status
(define-public (get-subscription-status (asset (string-ascii 32)))
    (let
        (
            (subscriber tx-sender)
        )
        (match (get-subscription-details subscriber asset)
            subscription-data
                (ok {
                    active: (get active subscription-data),
                    remaining-blocks: (- (get subscription-end subscription-data) block-height),
                    remaining-queries: (- (get max-queries subscription-data) (get queries-used subscription-data)),
                    subscription-type: (get subscription-type subscription-data)
                })
            ERR_INVALID_SUBSCRIPTION)))

;; Emergency functions
(define-public (emergency-revoke-subscription (subscriber principal) (asset (string-ascii 32)))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
        (match (get-subscription-details subscriber asset)
            subscription-data
                (ok (map-set price-feed-subscriptions { subscriber: subscriber, asset: asset }
                    (merge subscription-data { active: false })))
            ERR_INVALID_SUBSCRIPTION)))
