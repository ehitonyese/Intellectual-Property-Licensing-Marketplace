;; IP Licensing Marketplace Smart Contract
;; A decentralized marketplace for intellectual property licensing

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_NOT_FOUND (err u101))
(define-constant ERR_ALREADY_EXISTS (err u102))
(define-constant ERR_INVALID_PRICE (err u103))
(define-constant ERR_INVALID_DURATION (err u104))
(define-constant ERR_INSUFFICIENT_FUNDS (err u105))
(define-constant ERR_LICENSE_EXPIRED (err u106))
(define-constant ERR_ALREADY_LICENSED (err u107))
(define-constant ERR_NOT_ACTIVE (err u108))
(define-constant ERR_INVALID_ROYALTY (err u109))

;; Data Variables
(define-data-var platform-fee-percentage uint u250) ;; 2.5% (basis points)
(define-data-var ip-nonce uint u0)
(define-data-var license-nonce uint u0)

;; Data Maps

;; IP Asset Registry
(define-map ip-assets
    { ip-id: uint }
    {
        owner: principal,
        title: (string-ascii 100),
        description: (string-utf8 500),
        ip-type: (string-ascii 20), ;; patent, copyright, trademark, trade-secret
        price-per-duration: uint, ;; in microSTX
        duration-units: uint, ;; duration in seconds (e.g., 2592000 for 30 days)
        royalty-percentage: uint, ;; basis points (e.g., 500 = 5%)
        is-active: bool,
        total-licenses-issued: uint,
        created-at: uint
    }
)

;; License Registry
(define-map licenses
    { license-id: uint }
    {
        ip-id: uint,
        licensee: principal,
        licensor: principal,
        purchase-price: uint,
        start-time: uint,
        expiration-time: uint,
        is-active: bool,
        royalties-paid: uint
    }
)

;; User's Active Licenses (for quick lookup)
(define-map user-licenses
    { user: principal, ip-id: uint }
    { license-id: uint, expiration-time: uint }
)

;; IP Revenue Tracking
(define-map ip-revenue
    { ip-id: uint }
    { total-revenue: uint, total-royalties: uint }
)

;; Escrow for royalty payments
(define-map royalty-escrow
    { license-id: uint }
    { balance: uint }
)

;; Read-only functions

(define-read-only (get-ip-asset (ip-id uint))
    (map-get? ip-assets { ip-id: ip-id })
)

(define-read-only (get-license (license-id uint))
    (map-get? licenses { license-id: license-id })
)

(define-read-only (get-user-license (user principal) (ip-id uint))
    (map-get? user-licenses { user: user, ip-id: ip-id })
)

(define-read-only (get-ip-revenue (ip-id uint))
    (default-to { total-revenue: u0, total-royalties: u0 }
        (map-get? ip-revenue { ip-id: ip-id }))
)

(define-read-only (get-platform-fee)
    (var-get platform-fee-percentage)
)

(define-read-only (is-license-valid (license-id uint) (current-time uint))
    (match (map-get? licenses { license-id: license-id })
        license-data
            (and 
                (get is-active license-data)
                (>= current-time (get start-time license-data))
                (< current-time (get expiration-time license-data))
            )
        false
    )
)

(define-read-only (calculate-license-cost (ip-id uint))
    (match (map-get? ip-assets { ip-id: ip-id })
        ip-data
            (ok (get price-per-duration ip-data))
        ERR_NOT_FOUND
    )
)

(define-read-only (get-royalty-balance (license-id uint))
    (default-to { balance: u0 }
        (map-get? royalty-escrow { license-id: license-id }))
)

;; Private functions

(define-private (calculate-platform-fee (amount uint))
    (/ (* amount (var-get platform-fee-percentage)) u10000)
)

(define-private (calculate-royalty (amount uint) (royalty-rate uint))
    (/ (* amount royalty-rate) u10000)
)

;; Public functions

;; Register new IP asset
(define-public (register-ip-asset 
    (title (string-ascii 100))
    (description (string-utf8 500))
    (ip-type (string-ascii 20))
    (price-per-duration uint)
    (duration-units uint)
    (royalty-percentage uint)
    (created-time uint))
    (let
        (
            (new-ip-id (+ (var-get ip-nonce) u1))
        )
        ;; Validations
        (asserts! (> price-per-duration u0) ERR_INVALID_PRICE)
        (asserts! (> duration-units u0) ERR_INVALID_DURATION)
        (asserts! (<= royalty-percentage u5000) ERR_INVALID_ROYALTY) ;; Max 50%
        
        ;; Store IP asset
        (map-set ip-assets
            { ip-id: new-ip-id }
            {
                owner: tx-sender,
                title: title,
                description: description,
                ip-type: ip-type,
                price-per-duration: price-per-duration,
                duration-units: duration-units,
                royalty-percentage: royalty-percentage,
                is-active: true,
                total-licenses-issued: u0,
                created-at: created-time
            }
        )
        
        ;; Initialize revenue tracking
        (map-set ip-revenue
            { ip-id: new-ip-id }
            { total-revenue: u0, total-royalties: u0 }
        )
        
        (var-set ip-nonce new-ip-id)
        (ok new-ip-id)
    )
)

;; Purchase license
(define-public (purchase-license (ip-id uint) (current-time uint))
    (let
        (
            (ip-data (unwrap! (map-get? ip-assets { ip-id: ip-id }) ERR_NOT_FOUND))
            (license-price (get price-per-duration ip-data))
            (platform-fee (calculate-platform-fee license-price))
            (owner-payment (- license-price platform-fee))
            (new-license-id (+ (var-get license-nonce) u1))
            (expiration (+ current-time (get duration-units ip-data)))
            (existing-license (map-get? user-licenses { user: tx-sender, ip-id: ip-id }))
        )
        ;; Validations
        (asserts! (get is-active ip-data) ERR_NOT_ACTIVE)
        (asserts! (is-none existing-license) ERR_ALREADY_LICENSED)
        
        ;; Transfer payment to IP owner
        (try! (stx-transfer? owner-payment tx-sender (get owner ip-data)))
        
        ;; Transfer platform fee to contract owner
        (try! (stx-transfer? platform-fee tx-sender CONTRACT_OWNER))
        
        ;; Create license
        (map-set licenses
            { license-id: new-license-id }
            {
                ip-id: ip-id,
                licensee: tx-sender,
                licensor: (get owner ip-data),
                purchase-price: license-price,
                start-time: current-time,
                expiration-time: expiration,
                is-active: true,
                royalties-paid: u0
            }
        )
        
        ;; Track user's license
        (map-set user-licenses
            { user: tx-sender, ip-id: ip-id }
            { license-id: new-license-id, expiration-time: expiration }
        )
        
        ;; Update IP asset stats
        (map-set ip-assets
            { ip-id: ip-id }
            (merge ip-data { total-licenses-issued: (+ (get total-licenses-issued ip-data) u1) })
        )
        
        ;; Update revenue tracking
        (let ((revenue-data (get-ip-revenue ip-id)))
            (map-set ip-revenue
                { ip-id: ip-id }
                { 
                    total-revenue: (+ (get total-revenue revenue-data) owner-payment),
                    total-royalties: (get total-royalties revenue-data)
                }
            )
        )
        
        (var-set license-nonce new-license-id)
        (ok new-license-id)
    )
)

;; Pay royalties on a license
(define-public (pay-royalty (license-id uint) (amount uint))
    (let
        (
            (license-data (unwrap! (map-get? licenses { license-id: license-id }) ERR_NOT_FOUND))
            (ip-data (unwrap! (map-get? ip-assets { ip-id: (get ip-id license-data) }) ERR_NOT_FOUND))
            (royalty-amount (calculate-royalty amount (get royalty-percentage ip-data)))
            (escrow-data (get-royalty-balance license-id))
        )
        ;; Validations
        (asserts! (is-eq tx-sender (get licensee license-data)) ERR_UNAUTHORIZED)
        (asserts! (get is-active license-data) ERR_NOT_ACTIVE)
        
        ;; Transfer royalty to licensor
        (try! (stx-transfer? royalty-amount tx-sender (get licensor license-data)))
        
        ;; Update license royalties paid
        (map-set licenses
            { license-id: license-id }
            (merge license-data { royalties-paid: (+ (get royalties-paid license-data) royalty-amount) })
        )
        
        ;; Update IP revenue tracking
        (let ((revenue-data (get-ip-revenue (get ip-id license-data))))
            (map-set ip-revenue
                { ip-id: (get ip-id license-data) }
                { 
                    total-revenue: (get total-revenue revenue-data),
                    total-royalties: (+ (get total-royalties revenue-data) royalty-amount)
                }
            )
        )
        
        (ok true)
    )
)

;; Update IP asset status
(define-public (toggle-ip-status (ip-id uint))
    (let
        (
            (ip-data (unwrap! (map-get? ip-assets { ip-id: ip-id }) ERR_NOT_FOUND))
        )
        (asserts! (is-eq tx-sender (get owner ip-data)) ERR_UNAUTHORIZED)
        
        (map-set ip-assets
            { ip-id: ip-id }
            (merge ip-data { is-active: (not (get is-active ip-data)) })
        )
        (ok true)
    )
)

;; Update IP pricing
(define-public (update-ip-price (ip-id uint) (new-price uint))
    (let
        (
            (ip-data (unwrap! (map-get? ip-assets { ip-id: ip-id }) ERR_NOT_FOUND))
        )
        (asserts! (is-eq tx-sender (get owner ip-data)) ERR_UNAUTHORIZED)
        (asserts! (> new-price u0) ERR_INVALID_PRICE)
        
        (map-set ip-assets
            { ip-id: ip-id }
            (merge ip-data { price-per-duration: new-price })
        )
        (ok true)
    )
)

;; Revoke license (owner only)
(define-public (revoke-license (license-id uint))
    (let
        (
            (license-data (unwrap! (map-get? licenses { license-id: license-id }) ERR_NOT_FOUND))
            (ip-data (unwrap! (map-get? ip-assets { ip-id: (get ip-id license-data) }) ERR_NOT_FOUND))
        )
        (asserts! (is-eq tx-sender (get owner ip-data)) ERR_UNAUTHORIZED)
        
        (map-set licenses
            { license-id: license-id }
            (merge license-data { is-active: false })
        )
        (ok true)
    )
)

;; Update platform fee (contract owner only)
(define-public (update-platform-fee (new-fee uint))
    (begin
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
        (asserts! (<= new-fee u1000) ERR_INVALID_PRICE) ;; Max 10%
        (var-set platform-fee-percentage new-fee)
        (ok true)
    )
)