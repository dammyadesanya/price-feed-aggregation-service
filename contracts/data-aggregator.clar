;; Data Aggregator Smart Contract
;; Collects and aggregates price data from multiple sources

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_INVALID_PRICE (err u101))
(define-constant ERR_INVALID_SOURCE (err u102))
(define-constant ERR_INSUFFICIENT_SOURCES (err u103))
(define-constant ERR_PRICE_TOO_OLD (err u104))
(define-constant ERR_WEIGHT_TOO_LOW (err u105))
(define-constant ERR_ALREADY_EXISTS (err u106))
(define-constant MIN_PRICE u1)
(define-constant MAX_PRICE u1000000000000)
(define-constant MIN_WEIGHT u1)
(define-constant MAX_WEIGHT u100)
(define-constant MIN_SOURCES_REQUIRED u3)
(define-constant MAX_PRICE_AGE u144) ;; ~24 hours in blocks

;; Data Variables
(define-data-var contract-owner principal CONTRACT_OWNER)
(define-data-var aggregation-fee uint u1000)
(define-data-var last-update-block uint u0)
(define-data-var total-submissions uint u0)

;; Data Maps
(define-map authorized-sources 
    principal 
    { 
        weight: uint, 
        active: bool, 
        total-submissions: uint,
        last-submission-block: uint
    })

(define-map price-submissions 
    { source: principal, asset: (string-ascii 32), block: uint }
    { 
        price: uint, 
        timestamp: uint, 
        validated: bool 
    })

(define-map aggregated-prices 
    (string-ascii 32)
    { 
        price: uint, 
        block-height: uint, 
        sources-count: uint,
        total-weight: uint,
        last-updated: uint
    })

(define-map asset-configs
    (string-ascii 32)
    {
        min-sources: uint,
        deviation-threshold: uint,
        update-frequency: uint,
        active: bool
    })

(define-map source-reliability
    principal
    {
        accuracy-score: uint,
        deviation-count: uint,
        reputation-points: uint,
        penalty-count: uint
    })

;; Price history for trend analysis
(define-map price-history
    { asset: (string-ascii 32), block: uint }
    {
        price: uint,
        volume-weighted: bool,
        sources: (list 10 principal)
    })

;; Read-only functions
(define-read-only (get-contract-owner)
    (var-get contract-owner))

(define-read-only (get-aggregation-fee)
    (var-get aggregation-fee))

(define-read-only (is-authorized-source (source principal))
    (match (map-get? authorized-sources source)
        source-data (get active source-data)
        false))

(define-read-only (get-source-weight (source principal))
    (match (map-get? authorized-sources source)
        source-data (get weight source-data)
        u0))

(define-read-only (get-aggregated-price (asset (string-ascii 32)))
    (map-get? aggregated-prices asset))

(define-read-only (get-price-submission (source principal) (asset (string-ascii 32)) (block uint))
    (map-get? price-submissions { source: source, asset: asset, block: block }))

(define-read-only (get-asset-config (asset (string-ascii 32)))
    (map-get? asset-configs asset))

(define-read-only (get-source-reliability (source principal))
    (match (map-get? source-reliability source)
        reliability reliability
        { accuracy-score: u0, deviation-count: u0, reputation-points: u0, penalty-count: u0 }))

(define-read-only (get-price-history (asset (string-ascii 32)) (block uint))
    (map-get? price-history { asset: asset, block: block }))

(define-read-only (calculate-weighted-average (prices (list 10 { source: principal, price: uint, weight: uint })))
    (let 
        (
            (total-weighted-sum (fold sum-weighted-prices prices u0))
            (total-weights (fold sum-weights prices u0))
        )
        (if (> total-weights u0)
            (/ total-weighted-sum total-weights)
            u0)))

;; Helper function for weighted average calculation
(define-private (sum-weighted-prices (price-data { source: principal, price: uint, weight: uint }) (accumulator uint))
    (+ accumulator (* (get price price-data) (get weight price-data))))

(define-private (sum-weights (price-data { source: principal, price: uint, weight: uint }) (accumulator uint))
    (+ accumulator (get weight price-data)))

;; Validation functions
(define-private (is-valid-price (price uint))
    (and (>= price MIN_PRICE) (<= price MAX_PRICE)))

(define-private (is-price-recent (block uint))
    (<= (- block-height block) MAX_PRICE_AGE))

(define-private (is-valid-weight (weight uint))
    (and (>= weight MIN_WEIGHT) (<= weight MAX_WEIGHT)))

;; Administrative functions
(define-public (set-contract-owner (new-owner principal))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
        (ok (var-set contract-owner new-owner))))

(define-public (set-aggregation-fee (new-fee uint))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
        (ok (var-set aggregation-fee new-fee))))

(define-public (add-authorized-source (source principal) (weight uint))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
        (asserts! (is-valid-weight weight) ERR_WEIGHT_TOO_LOW)
        (asserts! (is-none (map-get? authorized-sources source)) ERR_ALREADY_EXISTS)
        (ok (map-set authorized-sources source 
            { 
                weight: weight, 
                active: true, 
                total-submissions: u0,
                last-submission-block: u0
            }))))

(define-public (update-source-weight (source principal) (new-weight uint))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
        (asserts! (is-valid-weight new-weight) ERR_WEIGHT_TOO_LOW)
        (match (map-get? authorized-sources source)
            source-data
                (ok (map-set authorized-sources source 
                    (merge source-data { weight: new-weight })))
            ERR_INVALID_SOURCE)))

(define-public (deactivate-source (source principal))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
        (match (map-get? authorized-sources source)
            source-data
                (ok (map-set authorized-sources source 
                    (merge source-data { active: false })))
            ERR_INVALID_SOURCE)))

(define-public (configure-asset (asset (string-ascii 32)) (min-sources uint) (deviation-threshold uint) (update-frequency uint))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
        (ok (map-set asset-configs asset
            {
                min-sources: min-sources,
                deviation-threshold: deviation-threshold,
                update-frequency: update-frequency,
                active: true
            }))))

;; Core functionality
(define-public (submit-price-data (asset (string-ascii 32)) (price uint))
    (let 
        (
            (source tx-sender)
            (current-block block-height)
        )
        (asserts! (is-authorized-source source) ERR_UNAUTHORIZED)
        (asserts! (is-valid-price price) ERR_INVALID_PRICE)
        
        ;; Record the price submission
        (map-set price-submissions 
            { source: source, asset: asset, block: current-block }
            { price: price, timestamp: (unwrap-panic (get-block-info? time current-block)), validated: false })
        
        ;; Update source statistics
        (match (map-get? authorized-sources source)
            source-data
                (map-set authorized-sources source
                    (merge source-data 
                        { 
                            total-submissions: (+ (get total-submissions source-data) u1),
                            last-submission-block: current-block
                        }))
            false)
        
        ;; Update total submissions counter
        (var-set total-submissions (+ (var-get total-submissions) u1))
        (ok true)))

(define-public (validate-and-aggregate (asset (string-ascii 32)) (sources-list (list 10 principal)))
    (let 
        (
            (current-block block-height)
            (price-data-list (map get-source-price-data sources-list))
            (valid-prices (filter is-valid-submission price-data-list))
            (sources-count (len valid-prices))
        )
        (asserts! (>= sources-count MIN_SOURCES_REQUIRED) ERR_INSUFFICIENT_SOURCES)
        
        (let 
            (
                (weighted-avg (calculate-weighted-average valid-prices))
                (total-weight (fold sum-weights valid-prices u0))
            )
            ;; Store aggregated price
            (map-set aggregated-prices asset
                {
                    price: weighted-avg,
                    block-height: current-block,
                    sources-count: sources-count,
                    total-weight: total-weight,
                    last-updated: (unwrap-panic (get-block-info? time current-block))
                })
            
            ;; Store in price history
            (map-set price-history { asset: asset, block: current-block }
                {
                    price: weighted-avg,
                    volume-weighted: true,
                    sources: sources-list
                })
            
            ;; Update last update block
            (var-set last-update-block current-block)
            (ok weighted-avg))))

;; Helper function to get source price data
(define-private (get-source-price-data (source principal))
    (let 
        (
            (source-weight (get-source-weight source))
        )
        { source: source, price: u0, weight: source-weight }))

;; Helper function to validate submissions
(define-private (is-valid-submission (price-data { source: principal, price: uint, weight: uint }))
    (and 
        (> (get weight price-data) u0)
        (> (get price price-data) u0)))

;; Update source reliability based on performance
(define-public (update-source-reliability (source principal) (accuracy-score uint))
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
        (let 
            (
                (current-reliability (get-source-reliability source))
                (new-reputation (+ (get reputation-points current-reliability) accuracy-score))
            )
            (map-set source-reliability source
                (merge current-reliability 
                    { 
                        accuracy-score: accuracy-score,
                        reputation-points: new-reputation
                    }))
            (ok true))))

;; Emergency functions
(define-public (emergency-pause)
    (begin
        (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_UNAUTHORIZED)
        ;; Implementation for emergency pause
        (ok true)))

(define-public (get-latest-price (asset (string-ascii 32)))
    (match (get-aggregated-price asset)
        price-data
            (if (is-price-recent (get block-height price-data))
                (ok (get price price-data))
                ERR_PRICE_TOO_OLD)
        ERR_INVALID_SOURCE))
