;; Automated Royalty Distribution Contract
;; Automatically distribute royalties to IP owners based on usage tracking

;; Constants and Error Codes
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-IP-NOT-FOUND (err u201))
(define-constant ERR-INVALID-INPUT (err u202))
(define-constant ERR-INSUFFICIENT-BALANCE (err u203))
(define-constant ERR-INVALID-PERCENTAGE (err u204))
(define-constant ERR-ROYALTY-NOT-FOUND (err u205))
(define-constant ERR-LICENSE-EXPIRED (err u206))
(define-constant ERR-LICENSE-NOT-FOUND (err u207))
(define-constant ERR-PAYMENT-FAILED (err u208))
(define-constant ERR-INVALID-SPLIT (err u209))
(define-constant ERR-ALREADY-EXISTS (err u210))
(define-constant ERR-CONTRACT-PAUSED (err u211))

;; Platform fee in basis points (100 = 1%)
(define-constant PLATFORM-FEE-BPS u100)

;; Maximum number of beneficiaries in a royalty split
(define-constant MAX-BENEFICIARIES u10)

;; Minimum royalty rate in basis points (1 = 0.01%)
(define-constant MIN-ROYALTY-RATE u1)

;; Maximum royalty rate in basis points (5000 = 50%)
(define-constant MAX-ROYALTY-RATE u5000)

;; Basis points total (10000 = 100%)
(define-constant BASIS-POINTS-TOTAL u10000)

;; Data Variables
(define-data-var total-royalty-configs uint u0)
(define-data-var total-revenue-processed uint u0)
(define-data-var platform-fee-percentage uint PLATFORM-FEE-BPS)
(define-data-var contract-paused bool false)
(define-data-var default-license-duration uint u1008)

;; Royalty split configuration for each IP
(define-map royalty-splits
  { ip-id: (string-ascii 64) }
  {
    owner: principal,
    royalty-rate: uint, ;; In basis points
    beneficiaries: (list 10 { recipient: principal, percentage: uint }),
    created-at: uint,
    updated-at: uint,
    is-active: bool,
    total-distributed: uint
  }
)

;; License agreements for IP usage
(define-map license-agreements
  { ip-id: (string-ascii 64), licensee: principal }
  {
    licensor: principal,
    license-type: uint, ;; 1=basic, 2=commercial, 3=exclusive
    royalty-rate: uint,
    start-block: uint,
    end-block: uint,
    payment-per-use: uint,
    total-paid: uint,
    usage-count: uint,
    is-active: bool
  }
)

;; Usage tracking for each IP and licensee
(define-map usage-tracking
  { ip-id: (string-ascii 64), licensee: principal, period: uint }
  {
    usage-amount: uint,
    revenue-generated: uint,
    royalties-owed: uint,
    royalties-paid: uint,
    last-payment-block: uint,
    payment-status: uint ;; 0=pending, 1=paid, 2=overdue
  }
)

;; Payment history for audit trails
(define-map payment-history
  { payment-id: uint }
  {
    ip-id: (string-ascii 64),
    payer: principal,
    total-amount: uint,
    platform-fee: uint,
    net-royalty: uint,
    payment-block: uint,
    beneficiaries-paid: (list 10 { recipient: principal, amount: uint })
  }
)

;; Revenue analytics per IP
(define-map revenue-analytics
  { ip-id: (string-ascii 64) }
  {
    total-revenue: uint,
    total-royalties: uint,
    total-usage-count: uint,
    unique-licensees: uint,
    last-payment-block: uint,
    average-payment: uint
  }
)

;; User earnings summary
(define-map user-earnings
  { user: principal }
  {
    total-earned: uint,
    total-paid: uint,
    pending-earnings: uint,
    ip-count: uint,
    last-payout: uint
  }
)

;; Private Helper Functions

;; Calculate royalty amount based on revenue and rate
(define-private (calculate-royalty (revenue uint) (rate uint))
  (/ (* revenue rate) BASIS-POINTS-TOTAL)
)

;; Calculate platform fee
(define-private (calculate-platform-fee (amount uint))
  (/ (* amount (var-get platform-fee-percentage)) BASIS-POINTS-TOTAL)
)

;; Validate royalty split percentages sum to 100%
(define-private (validate-split-percentages (beneficiaries (list 10 { recipient: principal, percentage: uint })))
  (is-eq (fold + (map get-percentage beneficiaries) u0) BASIS-POINTS-TOTAL)
)

;; Helper to extract percentage from beneficiary tuple
(define-private (get-percentage (beneficiary { recipient: principal, percentage: uint }))
  (get percentage beneficiary)
)

;; Generate unique payment ID
(define-private (generate-payment-id)
  (+ (* stacks-block-height u1000) (var-get total-revenue-processed))
)

;; Update user earnings statistics
(define-private (update-user-earnings (user principal) (amount uint))
  (let (
    (current-earnings (default-to
      { total-earned: u0, total-paid: u0, pending-earnings: u0, ip-count: u0, last-payout: u0 }
      (map-get? user-earnings { user: user })
    ))
  )
    (map-set user-earnings { user: user }
      (merge current-earnings {
        total-earned: (+ (get total-earned current-earnings) amount),
        pending-earnings: (+ (get pending-earnings current-earnings) amount)
      })
    )
  )
)

;; Distribute royalties to beneficiaries - simplified version
(define-private (distribute-to-beneficiaries 
  (net-amount uint)
  (beneficiaries (list 10 { recipient: principal, percentage: uint }))
)
  (map (lambda (beneficiary)
    (let (
      (recipient (get recipient beneficiary))
      (percentage (get percentage beneficiary))
      (payout-amount (/ (* net-amount percentage) BASIS-POINTS-TOTAL))
    )
      (begin
        (unwrap-panic (as-contract (stx-transfer? payout-amount tx-sender recipient)))
        (update-user-earnings recipient payout-amount)
        { recipient: recipient, amount: payout-amount }
      )
    )
  ) beneficiaries)
)

;; Public Functions - Royalty Configuration

;; Setup royalty split for an IP
(define-public (setup-royalty-split
  (ip-id (string-ascii 64))
  (royalty-rate uint)
  (beneficiaries (list 10 { recipient: principal, percentage: uint }))
)
  (begin
    ;; Validate contract state and inputs
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (and (>= royalty-rate MIN-ROYALTY-RATE) (<= royalty-rate MAX-ROYALTY-RATE)) ERR-INVALID-PERCENTAGE)
    (asserts! (<= (len beneficiaries) MAX-BENEFICIARIES) ERR-INVALID-INPUT)
    (asserts! (validate-split-percentages beneficiaries) ERR-INVALID-SPLIT)
    
    ;; Check if royalty split already exists
    (asserts! (is-none (map-get? royalty-splits { ip-id: ip-id })) ERR-ALREADY-EXISTS)
    
    ;; Create royalty split configuration
    (map-set royalty-splits { ip-id: ip-id }
      {
        owner: tx-sender,
        royalty-rate: royalty-rate,
        beneficiaries: beneficiaries,
        created-at: stacks-block-height,
        updated-at: stacks-block-height,
        is-active: true,
        total-distributed: u0
      }
    )
    
    ;; Initialize revenue analytics
    (map-set revenue-analytics { ip-id: ip-id }
      {
        total-revenue: u0,
        total-royalties: u0,
        total-usage-count: u0,
        unique-licensees: u0,
        last-payment-block: u0,
        average-payment: u0
      }
    )
    
    ;; Update statistics
    (var-set total-royalty-configs (+ (var-get total-royalty-configs) u1))
    
    (ok ip-id)
  )
)

;; Create license agreement for IP usage
(define-public (create-license
  (ip-id (string-ascii 64))
  (licensee principal)
  (license-type uint)
  (payment-per-use uint)
  (duration-blocks uint)
)
  (let (
    (royalty-config (unwrap! (map-get? royalty-splits { ip-id: ip-id }) ERR-IP-NOT-FOUND))
  )
    ;; Validate inputs and authorization
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (is-eq tx-sender (get owner royalty-config)) ERR-NOT-AUTHORIZED)
    (asserts! (and (>= license-type u1) (<= license-type u3)) ERR-INVALID-INPUT)
    (asserts! (> payment-per-use u0) ERR-INVALID-INPUT)
    
    ;; Create license agreement
    (map-set license-agreements { ip-id: ip-id, licensee: licensee }
      {
        licensor: tx-sender,
        license-type: license-type,
        royalty-rate: (get royalty-rate royalty-config),
        start-block: stacks-block-height,
        end-block: (+ stacks-block-height duration-blocks),
        payment-per-use: payment-per-use,
        total-paid: u0,
        usage-count: u0,
        is-active: true
      }
    )
    
    (ok true)
  )
)

;; Track IP usage and trigger royalty calculation
(define-public (track-usage
  (ip-id (string-ascii 64))
  (usage-amount uint)
  (revenue-generated uint)
)
  (let (
    (royalty-config (unwrap! (map-get? royalty-splits { ip-id: ip-id }) ERR-IP-NOT-FOUND))
    (license (unwrap! (map-get? license-agreements { ip-id: ip-id, licensee: tx-sender }) ERR-LICENSE-NOT-FOUND))
    (current-period (/ stacks-block-height u1008)) ;; Weekly periods
  )
    ;; Validate license and contract state
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (get is-active license) ERR-LICENSE-NOT-FOUND)
    (asserts! (< stacks-block-height (get end-block license)) ERR-LICENSE-EXPIRED)
    
    ;; Calculate royalties owed
    (let (
      (royalties-owed (calculate-royalty revenue-generated (get royalty-rate license)))
      (current-tracking (default-to
        { usage-amount: u0, revenue-generated: u0, royalties-owed: u0, 
          royalties-paid: u0, last-payment-block: u0, payment-status: u0 }
        (map-get? usage-tracking { ip-id: ip-id, licensee: tx-sender, period: current-period })
      ))
    )
      ;; Update usage tracking
      (map-set usage-tracking { ip-id: ip-id, licensee: tx-sender, period: current-period }
        (merge current-tracking {
          usage-amount: (+ (get usage-amount current-tracking) usage-amount),
          revenue-generated: (+ (get revenue-generated current-tracking) revenue-generated),
          royalties-owed: (+ (get royalties-owed current-tracking) royalties-owed)
        })
      )
      
      ;; Update license agreement usage count
      (map-set license-agreements { ip-id: ip-id, licensee: tx-sender }
        (merge license {
          usage-count: (+ (get usage-count license) usage-amount)
        })
      )
    )
    
    (ok true)
  )
)

;; Process royalty payment
(define-public (pay-royalties
  (ip-id (string-ascii 64))
  (period uint)
)
  (let (
    (royalty-config (unwrap! (map-get? royalty-splits { ip-id: ip-id }) ERR-IP-NOT-FOUND))
    (usage-data (unwrap! (map-get? usage-tracking { ip-id: ip-id, licensee: tx-sender, period: period }) ERR-ROYALTY-NOT-FOUND))
    (total-owed (get royalties-owed usage-data))
    (platform-fee (calculate-platform-fee total-owed))
    (net-royalty (- total-owed platform-fee))
    (payment-id (generate-payment-id))
  )
    ;; Validate payment requirements
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (> total-owed u0) ERR-INVALID-INPUT)
    (asserts! (is-eq (get payment-status usage-data) u0) ERR-PAYMENT-FAILED) ;; Must be pending
    (asserts! (>= (stx-get-balance tx-sender) total-owed) ERR-INSUFFICIENT-BALANCE)
    
    ;; Transfer platform fee
    (try! (stx-transfer? platform-fee tx-sender (as-contract tx-sender)))
    
    ;; Distribute royalties to beneficiaries
    (let (
      (beneficiaries-paid (distribute-to-beneficiaries net-royalty (get beneficiaries royalty-config)))
    )
      ;; Record payment in history
      (map-set payment-history { payment-id: payment-id }
        {
          ip-id: ip-id,
          payer: tx-sender,
          total-amount: total-owed,
          platform-fee: platform-fee,
          net-royalty: net-royalty,
          payment-block: stacks-block-height,
          beneficiaries-paid: beneficiaries-paid
        }
      )
      
      ;; Update usage tracking as paid
      (map-set usage-tracking { ip-id: ip-id, licensee: tx-sender, period: period }
        (merge usage-data {
          royalties-paid: total-owed,
          last-payment-block: stacks-block-height,
          payment-status: u1
        })
      )
      
      ;; Update royalty split total
      (map-set royalty-splits { ip-id: ip-id }
        (merge royalty-config {
          total-distributed: (+ (get total-distributed royalty-config) net-royalty)
        })
      )
      
      ;; Update revenue analytics
      (let (
        (current-analytics (unwrap-panic (map-get? revenue-analytics { ip-id: ip-id })))
      )
        (map-set revenue-analytics { ip-id: ip-id }
          (merge current-analytics {
            total-revenue: (+ (get total-revenue current-analytics) (get revenue-generated usage-data)),
            total-royalties: (+ (get total-royalties current-analytics) net-royalty),
            total-usage-count: (+ (get total-usage-count current-analytics) (get usage-amount usage-data)),
            last-payment-block: stacks-block-height
          })
        )
      )
      
      ;; Update global statistics
      (var-set total-revenue-processed (+ (var-get total-revenue-processed) total-owed))
      
      (ok payment-id)
    )
  )
)

;; Read-Only Functions

;; Get royalty split configuration
(define-read-only (get-royalty-split (ip-id (string-ascii 64)))
  (map-get? royalty-splits { ip-id: ip-id })
)

;; Get license agreement details
(define-read-only (get-license (ip-id (string-ascii 64)) (licensee principal))
  (map-get? license-agreements { ip-id: ip-id, licensee: licensee })
)

;; Get usage tracking data
(define-read-only (get-usage-data (ip-id (string-ascii 64)) (licensee principal) (period uint))
  (map-get? usage-tracking { ip-id: ip-id, licensee: licensee, period: period })
)

;; Get payment history
(define-read-only (get-payment-history (payment-id uint))
  (map-get? payment-history { payment-id: payment-id })
)

;; Get revenue analytics for IP
(define-read-only (get-revenue-analytics (ip-id (string-ascii 64)))
  (map-get? revenue-analytics { ip-id: ip-id })
)

;; Get user earnings summary
(define-read-only (get-user-earnings (user principal))
  (map-get? user-earnings { user: user })
)

;; Calculate pending royalties for a licensee
(define-read-only (calculate-pending-royalties (ip-id (string-ascii 64)) (licensee principal))
  (let (
    (current-period (/ stacks-block-height u1008))
    (usage-data (map-get? usage-tracking { ip-id: ip-id, licensee: licensee, period: current-period }))
  )
    (match usage-data
      data (if (is-eq (get payment-status data) u0)
             (some (get royalties-owed data))
             none)
      none
    )
  )
)

;; Check if license is active
(define-read-only (is-license-active (ip-id (string-ascii 64)) (licensee principal))
  (match (map-get? license-agreements { ip-id: ip-id, licensee: licensee })
    license (and 
              (get is-active license)
              (< stacks-block-height (get end-block license))
            )
    false
  )
)

;; Get total revenue processed
(define-read-only (get-total-revenue-processed)
  (var-get total-revenue-processed)
)

;; Get platform fee percentage
(define-read-only (get-platform-fee-percentage)
  (var-get platform-fee-percentage)
)

;; Admin Functions (Contract Owner Only)

;; Update platform fee percentage
(define-public (update-platform-fee (new-fee-percentage uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (<= new-fee-percentage u1000) ERR-INVALID-PERCENTAGE) ;; Max 10%
    (var-set platform-fee-percentage new-fee-percentage)
    (ok true)
  )
)

;; Pause contract operations
(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set contract-paused true)
    (ok true)
  )
)

;; Resume contract operations
(define-public (resume-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set contract-paused false)
    (ok true)
  )
)

;; Emergency withdrawal of platform fees (owner only)
(define-public (withdraw-platform-fees (amount uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (try! (as-contract (stx-transfer? amount tx-sender CONTRACT-OWNER)))
    (ok amount)
  )
)

