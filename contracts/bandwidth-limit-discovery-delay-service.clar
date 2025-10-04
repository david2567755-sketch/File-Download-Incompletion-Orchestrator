;; Bandwidth Limit Discovery Delay Service Contract
;; Reveals data caps only after initiating multiple simultaneous 4K video downloads
;; Part of the File Download Incompletion Orchestrator system

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_NOT_AUTHORIZED (err u300))
(define-constant ERR_INVALID_USER (err u301))
(define-constant ERR_USER_NOT_FOUND (err u302))
(define-constant ERR_INVALID_DOWNLOAD_SIZE (err u303))
(define-constant ERR_BANDWIDTH_EXCEEDED (err u304))
(define-constant ERR_INVALID_TIER (err u305))
(define-constant ERR_DISCOVERY_NOT_TRIGGERED (err u306))

;; Bandwidth tier constants (in GB)
(define-constant TIER_BASIC_LIMIT u50)
(define-constant TIER_PREMIUM_LIMIT u200)
(define-constant TIER_UNLIMITED_LIMIT u10000)

;; Download size thresholds (in GB)
(define-constant SIZE_4K_VIDEO u25)
(define-constant SIZE_HD_VIDEO u5)
(define-constant SIZE_LARGE_FILE u10)
(define-constant SIZE_MASSIVE_FILE u100)

;; Discovery trigger thresholds
(define-constant SIMULTANEOUS_DOWNLOAD_THRESHOLD u3)
(define-constant TOTAL_SIZE_THRESHOLD u75)
(define-constant DISCOVERY_DELAY_BLOCKS u10)

;; Bandwidth tiers
(define-constant TIER_BASIC u0)
(define-constant TIER_PREMIUM u1)
(define-constant TIER_UNLIMITED u2)

;; Data Maps and Variables

;; Track user bandwidth monitoring and usage
(define-map user-bandwidth-status
  { user: principal }
  {
    tier: uint,
    monthly-limit: uint,
    current-usage: uint,
    discovery-triggered: bool,
    discovery-block: uint,
    simultaneous-downloads: uint,
    total-download-attempts: uint,
    cap-revealed-at-usage: uint,
    monitoring-start-time: uint,
    last-activity-time: uint
  }
)

;; Track individual downloads for each user
(define-map user-downloads
  { user: principal, download-id: uint }
  {
    size: uint,
    start-time: uint,
    is-active: bool,
    is-4k-video: bool,
    priority-level: uint
  }
)

;; Track bandwidth discovery events
(define-map bandwidth-discoveries
  { user: principal, discovery-id: uint }
  {
    trigger-time: uint,
    usage-at-discovery: uint,
    simultaneous-count: uint,
    total-size-triggered: uint,
    delay-blocks: uint,
    cap-revealed: bool
  }
)

;; Global service statistics
(define-data-var total-users-monitored uint u0)
(define-data-var total-discoveries-triggered uint u0)
(define-data-var total-caps-revealed uint u0)
(define-data-var average-discovery-delay uint u0)
(define-data-var next-download-id uint u1)
(define-data-var next-discovery-id uint u1)

;; Private Functions

;; Determine user tier based on usage patterns
(define-private (determine-user-tier (user principal))
  (let (
    (user-hash (mod (len (unwrap-panic (to-consensus-buff? user))) u1000))
    (random-factor (mod (+ stacks-block-height user-hash) u100))
  )
    (if (< random-factor u60)
        TIER_BASIC
        (if (< random-factor u85)
            TIER_PREMIUM
            TIER_UNLIMITED
        )
    )
  )
)

;; Calculate bandwidth limit for tier
(define-private (get-tier-limit (tier uint))
  (if (is-eq tier TIER_BASIC)
      TIER_BASIC_LIMIT
      (if (is-eq tier TIER_PREMIUM)
          TIER_PREMIUM_LIMIT
          TIER_UNLIMITED_LIMIT
      )
  )
)

;; Check if download qualifies as 4K video
(define-private (is-4k-video-download (size uint))
  (>= size SIZE_4K_VIDEO)
)

;; Calculate discovery trigger conditions
(define-private (should-trigger-discovery (user principal) (new-download-size uint))
  (match (map-get? user-bandwidth-status { user: user })
    status-data
      (let (
        (new-simultaneous (+ (get simultaneous-downloads status-data) u1))
        (new-usage (+ (get current-usage status-data) new-download-size))
      )
        (and
          (not (get discovery-triggered status-data))
          (or
            (>= new-simultaneous SIMULTANEOUS_DOWNLOAD_THRESHOLD)
            (>= new-usage TOTAL_SIZE_THRESHOLD)
            (and (>= new-simultaneous u2) (is-4k-video-download new-download-size))
          )
        )
      )
    false
  )
)

;; Trigger bandwidth cap discovery with delay
(define-private (trigger-cap-discovery (user principal) (current-usage uint) (simultaneous-count uint))
  (let (
    (discovery-id (var-get next-discovery-id))
    (current-time stacks-block-height)
    (delay-blocks DISCOVERY_DELAY_BLOCKS)
  )
    ;; Record discovery event
    (map-set bandwidth-discoveries
      { user: user, discovery-id: discovery-id }
      {
        trigger-time: current-time,
        usage-at-discovery: current-usage,
        simultaneous-count: simultaneous-count,
        total-size-triggered: current-usage,
        delay-blocks: delay-blocks,
        cap-revealed: false
      }
    )
    
    ;; Update global counters
    (var-set next-discovery-id (+ discovery-id u1))
    (var-set total-discoveries-triggered (+ (var-get total-discoveries-triggered) u1))
    
    ;; Return discovery trigger info
    {
      discovery-id: discovery-id,
      delay-blocks: delay-blocks,
      reveal-at-block: (+ current-time delay-blocks)
    }
  )
)

;; Update global statistics
(define-private (update-discovery-statistics (delay-used uint))
  (begin
    (var-set average-discovery-delay
      (/ (+ (* (var-get average-discovery-delay) (var-get total-discoveries-triggered))
            delay-used)
         (+ (var-get total-discoveries-triggered) u1)))
  )
)

;; Get current timestamp
(define-private (get-current-timestamp)
  stacks-block-height
)

;; Public Functions

;; Start monitoring bandwidth for a user
(define-public (start-monitoring (user principal))
  (let (
    (current-time (get-current-timestamp))
    (user-tier (determine-user-tier user))
    (tier-limit (get-tier-limit user-tier))
  )
    ;; Only allow self-monitoring or contract owner
    (asserts! (or (is-eq tx-sender user) (is-eq tx-sender CONTRACT_OWNER)) ERR_NOT_AUTHORIZED)
    
    (map-set user-bandwidth-status
      { user: user }
      {
        tier: user-tier,
        monthly-limit: tier-limit,
        current-usage: u0,
        discovery-triggered: false,
        discovery-block: u0,
        simultaneous-downloads: u0,
        total-download-attempts: u0,
        cap-revealed-at-usage: u0,
        monitoring-start-time: current-time,
        last-activity-time: current-time
      }
    )
    
    ;; Update global counter
    (var-set total-users-monitored (+ (var-get total-users-monitored) u1))
    
    (ok {
      tier: user-tier,
      monthly-limit: tier-limit,
      monitoring-started: current-time
    })
  )
)

;; Add a new download and check for discovery triggers
(define-public (add-download (user principal) (size uint) (is-video bool))
  (let (
    (status-data (unwrap! (map-get? user-bandwidth-status { user: user }) ERR_USER_NOT_FOUND))
    (current-time (get-current-timestamp))
    (new-download-id (var-get next-download-id))
    (should-trigger (should-trigger-discovery user size))
  )
    ;; Only allow self-monitoring or contract owner
    (asserts! (or (is-eq tx-sender user) (is-eq tx-sender CONTRACT_OWNER)) ERR_NOT_AUTHORIZED)
    (asserts! (> size u0) ERR_INVALID_DOWNLOAD_SIZE)
    
    ;; Add download record
    (map-set user-downloads
      { user: user, download-id: new-download-id }
      {
        size: size,
        start-time: current-time,
        is-active: true,
        is-4k-video: (and is-video (is-4k-video-download size)),
        priority-level: (if (is-4k-video-download size) u3 u1)
      }
    )
    
    ;; Update user status
    (let (
      (new-simultaneous (+ (get simultaneous-downloads status-data) u1))
      (new-usage (+ (get current-usage status-data) size))
      (discovery-info (if should-trigger
                        (trigger-cap-discovery user new-usage new-simultaneous)
                        { discovery-id: u0, delay-blocks: u0, reveal-at-block: u0 }))
    )
      (map-set user-bandwidth-status
        { user: user }
        (merge status-data {
          current-usage: new-usage,
          simultaneous-downloads: new-simultaneous,
          total-download-attempts: (+ (get total-download-attempts status-data) u1),
          discovery-triggered: (or (get discovery-triggered status-data) should-trigger),
          discovery-block: (if should-trigger (get reveal-at-block discovery-info) (get discovery-block status-data)),
          last-activity-time: current-time
        })
      )
      
      ;; Update global counter
      (var-set next-download-id (+ new-download-id u1))
      
      (ok {
        download-id: new-download-id,
        current-usage: new-usage,
        simultaneous-downloads: new-simultaneous,
        discovery-triggered: should-trigger,
        discovery-info: discovery-info
      })
    )
  )
)

;; Manually trigger cap discovery (for testing)
(define-public (trigger-cap-discovery-manual (user principal))
  (let (
    (status-data (unwrap! (map-get? user-bandwidth-status { user: user }) ERR_USER_NOT_FOUND))
  )
    ;; Only allow self-triggering or contract owner
    (asserts! (or (is-eq tx-sender user) (is-eq tx-sender CONTRACT_OWNER)) ERR_NOT_AUTHORIZED)
    (asserts! (not (get discovery-triggered status-data)) ERR_DISCOVERY_NOT_TRIGGERED)
    
    (let (
      (discovery-info (trigger-cap-discovery 
                        user 
                        (get current-usage status-data) 
                        (get simultaneous-downloads status-data)))
    )
      ;; Update status to show discovery triggered
      (map-set user-bandwidth-status
        { user: user }
        (merge status-data {
          discovery-triggered: true,
          discovery-block: (get reveal-at-block discovery-info)
        })
      )
      
      (ok discovery-info)
    )
  )
)

;; Reveal bandwidth cap (called after discovery delay)
(define-public (reveal-bandwidth-cap (user principal) (discovery-id uint))
  (let (
    (status-data (unwrap! (map-get? user-bandwidth-status { user: user }) ERR_USER_NOT_FOUND))
    (discovery-data (unwrap! (map-get? bandwidth-discoveries { user: user, discovery-id: discovery-id }) ERR_DISCOVERY_NOT_TRIGGERED))
    (current-time (get-current-timestamp))
  )
    ;; Check if enough time has passed for revelation
    (asserts! (>= current-time (+ (get trigger-time discovery-data) (get delay-blocks discovery-data))) ERR_DISCOVERY_NOT_TRIGGERED)
    
    ;; Update discovery record
    (map-set bandwidth-discoveries
      { user: user, discovery-id: discovery-id }
      (merge discovery-data {
        cap-revealed: true
      })
    )
    
    ;; Update user status
    (map-set user-bandwidth-status
      { user: user }
      (merge status-data {
        cap-revealed-at-usage: (get current-usage status-data)
      })
    )
    
    ;; Update global statistics
    (var-set total-caps-revealed (+ (var-get total-caps-revealed) u1))
    (update-discovery-statistics (get delay-blocks discovery-data))
    
    (ok {
      tier: (get tier status-data),
      monthly-limit: (get monthly-limit status-data),
      current-usage: (get current-usage status-data),
      usage-percentage: (/ (* (get current-usage status-data) u100) (get monthly-limit status-data)),
      revelation-time: current-time
    })
  )
)

;; Complete a download (reduces simultaneous count)
(define-public (complete-download (user principal) (download-id uint))
  (let (
    (status-data (unwrap! (map-get? user-bandwidth-status { user: user }) ERR_USER_NOT_FOUND))
    (download-data (unwrap! (map-get? user-downloads { user: user, download-id: download-id }) ERR_INVALID_DOWNLOAD_SIZE))
  )
    ;; Only allow self-completion or contract owner
    (asserts! (or (is-eq tx-sender user) (is-eq tx-sender CONTRACT_OWNER)) ERR_NOT_AUTHORIZED)
    (asserts! (get is-active download-data) ERR_INVALID_DOWNLOAD_SIZE)
    
    ;; Mark download as complete
    (map-set user-downloads
      { user: user, download-id: download-id }
      (merge download-data {
        is-active: false
      })
    )
    
    ;; Update simultaneous download count
    (map-set user-bandwidth-status
      { user: user }
      (merge status-data {
        simultaneous-downloads: (if (> (get simultaneous-downloads status-data) u0)
                                   (- (get simultaneous-downloads status-data) u1)
                                   u0)
      })
    )
    
    (ok true)
  )
)

;; Read-only functions

;; Get bandwidth status for a user
(define-read-only (get-bandwidth-status (user principal))
  (map-get? user-bandwidth-status { user: user })
)

;; Get download information
(define-read-only (get-download-info (user principal) (download-id uint))
  (map-get? user-downloads { user: user, download-id: download-id })
)

;; Get discovery event information
(define-read-only (get-discovery-info (user principal) (discovery-id uint))
  (map-get? bandwidth-discoveries { user: user, discovery-id: discovery-id })
)

;; Get global service statistics
(define-read-only (get-service-stats)
  {
    total-users: (var-get total-users-monitored),
    total-discoveries: (var-get total-discoveries-triggered),
    total-caps-revealed: (var-get total-caps-revealed),
    average-delay: (var-get average-discovery-delay),
    next-download-id: (var-get next-download-id),
    next-discovery-id: (var-get next-discovery-id)
  }
)

;; Check if cap should be revealed for user
(define-read-only (check-cap-revelation-eligibility (user principal) (discovery-id uint))
  (match (map-get? bandwidth-discoveries { user: user, discovery-id: discovery-id })
    discovery-data 
      (ok {
        can-reveal: (>= stacks-block-height (+ (get trigger-time discovery-data) (get delay-blocks discovery-data))),
        blocks-remaining: (if (>= stacks-block-height (+ (get trigger-time discovery-data) (get delay-blocks discovery-data)))
                            u0
                            (- (+ (get trigger-time discovery-data) (get delay-blocks discovery-data)) stacks-block-height)),
        already-revealed: (get cap-revealed discovery-data)
      })
    ERR_DISCOVERY_NOT_TRIGGERED
  )
)

;; Calculate usage percentage for user
(define-read-only (get-usage-percentage (user principal))
  (match (map-get? user-bandwidth-status { user: user })
    status-data (ok (/ (* (get current-usage status-data) u100) (get monthly-limit status-data)))
    ERR_USER_NOT_FOUND
  )
)
