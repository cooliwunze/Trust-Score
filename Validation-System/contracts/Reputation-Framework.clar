;; Decentralized Identity Verification System Smart Contract
;;
;; A trustless identity verification protocol leveraging cryptoeconomic mechanisms to establish
;; reputation-based digital identities. Participants stake tokens as collateral, accumulate
;; peer endorsements from verified members, and maintain time-decayed reputation scores.
;; The system employs stake-weighted validation and temporal trust mechanics to resist
;; sybil attacks without requiring centralized identity authorities.

;; Administrative control and protocol configuration
(define-data-var admin-address principal tx-sender)
(define-data-var min-collateral-amount uint u1000000)
(define-data-var required-endorsement-count uint u3)
(define-data-var blocks-between-endorsements uint u144)
(define-data-var daily-reputation-decay-rate uint u10)
(define-data-var verification-validity-period uint u4320)

;; Error code definitions for failed operations
(define-constant ERR-UNAUTHORIZED-ACCESS u1)
(define-constant ERR-DUPLICATE-ENDORSEMENT u2)
(define-constant ERR-INSUFFICIENT-STAKE u3)
(define-constant ERR-TIMELOCK-ACTIVE u4)
(define-constant ERR-SELF-ENDORSEMENT-FORBIDDEN u5)
(define-constant ERR-ACCOUNT-SUSPENDED u6)
(define-constant ERR-REPUTATION-TOO-LOW u7)
(define-constant ERR-VERIFICATION-FAILED u8)
(define-constant ERR-INVALID-PARAMETER u9)
(define-constant ERR-ARITHMETIC-OVERFLOW u10)
(define-constant ERR-INVALID-PRINCIPAL u11)
(define-constant ERR-INVALID-TEXT-INPUT u12)

;; Protocol-wide calculation constants
(define-constant max-reputation-cap u1000)
(define-constant min-reporter-reputation-threshold u500)
(define-constant reputation-calculation-precision u100)
(define-constant stake-to-reputation-multiplier u30)
(define-constant endorsement-to-reputation-multiplier u20)
(define-constant blocks-in-one-day u144)
(define-constant reputation-points-per-endorsement u10)

;; Stores collateral deposits locked by network participants
(define-map user-collateral-deposits
  { user: principal }
  {
    staked-tokens: uint,
    release-block-height: uint
  })

;; Tracks validation endorsements received by participants
(define-map user-validation-records
  { user: principal }
  {
    endorsement-count: uint,
    most-recent-endorsement-block: uint
  })

;; Maintains calculated reputation metrics with timestamps
(define-map user-reputation-scores
  { user: principal }
  {
    reputation-value: uint,
    score-updated-at-block: uint
  })

;; Records individual validation relationships between users
(define-map peer-validation-ledger
  { endorser: principal, endorsed-user: principal }
  {
    validation-block-height: uint,
    endorser-reputation-weight: uint
  })

;; Manages suspended user accounts with documented violations
(define-map account-suspension-registry
  { flagged-user: principal }
  {
    currently-suspended: bool,
    violation-description: (string-utf8 100)
  })

;; Retrieves the current blockchain block height
(define-private (fetch-current-block-height)
  block-height)

;; Returns the lesser of two unsigned integer values
(define-private (select-minimum-value (value-a uint) (value-b uint))
  (if (<= value-a value-b) value-a value-b))

;; Performs safe addition with overflow detection
(define-private (checked-addition (operand-a uint) (operand-b uint))
  (let ((sum-result (+ operand-a operand-b)))
    (if (>= sum-result operand-a)
        (ok sum-result)
        (err ERR-ARITHMETIC-OVERFLOW))))

;; Determines if a user account has active suspension status
(define-private (check-suspension-status (user principal))
  (is-some (map-get? account-suspension-registry { flagged-user: user })))

;; Computes time-decayed reputation score based on stake, endorsements, and elapsed time
(define-read-only (compute-current-reputation (user principal))
  (let
    (
      (collateral-data (default-to { staked-tokens: u0, release-block-height: u0 }
                              (map-get? user-collateral-deposits { user: user })))
      (validation-data (default-to { endorsement-count: u0, most-recent-endorsement-block: u0 }
                                   (map-get? user-validation-records { user: user })))
      (reputation-data (default-to { reputation-value: u0, score-updated-at-block: u0 }
                                  (map-get? user-reputation-scores { user: user })))
      (current-block (fetch-current-block-height))
      (collateral-ratio (/ (get staked-tokens collateral-data) (var-get min-collateral-amount)))
      (endorsement-contribution (* (get endorsement-count validation-data) reputation-points-per-endorsement))
      (elapsed-blocks (if (> current-block (get score-updated-at-block reputation-data))
                             (- current-block (get score-updated-at-block reputation-data))
                             u0))
      (decay-factor (select-minimum-value u100
                                      (* (var-get daily-reputation-decay-rate)
                                         (/ elapsed-blocks blocks-in-one-day))))
      (survival-factor (- u100 decay-factor))
      (raw-reputation (+ (* collateral-ratio stake-to-reputation-multiplier)
                         (* endorsement-contribution endorsement-to-reputation-multiplier)))
      (adjusted-reputation (/ (* raw-reputation survival-factor) reputation-calculation-precision))
    )
    (select-minimum-value max-reputation-cap adjusted-reputation)))

;; Persists updated reputation calculation to storage
(define-private (store-updated-reputation (user principal))
  (let
    (
      (calculated-score (compute-current-reputation user))
      (current-block (fetch-current-block-height))
    )
    (map-set user-reputation-scores
      { user: user }
      { reputation-value: calculated-score, score-updated-at-block: current-block })
    calculated-score))

;; Accepts token deposits as reputation collateral with configurable lock periods
(define-public (stake-collateral (deposit-amount uint) (lockup-blocks uint))
  (begin
    (asserts! (> deposit-amount u0) (err ERR-INVALID-PARAMETER))
    (asserts! (> lockup-blocks u0) (err ERR-INVALID-PARAMETER))
    
    (let
      (
        (staking-user tx-sender)
        (current-collateral (default-to { staked-tokens: u0, release-block-height: u0 }
                                  (map-get? user-collateral-deposits { user: staking-user })))
        (current-block (fetch-current-block-height))
        (calculated-release-block (+ current-block lockup-blocks))
        (effective-release-block (if (> (get release-block-height current-collateral) calculated-release-block)
                                (get release-block-height current-collateral)
                                calculated-release-block))
      )
      (begin
        (asserts! (not (check-suspension-status staking-user)) (err ERR-ACCOUNT-SUSPENDED))
        
        (try! (stx-transfer? deposit-amount staking-user (as-contract tx-sender)))
        
        (match (checked-addition (get staked-tokens current-collateral) deposit-amount)
          updated-collateral (begin
            (map-set user-collateral-deposits
              { user: staking-user }
              {
                staked-tokens: updated-collateral,
                release-block-height: effective-release-block
              })
            
            (store-updated-reputation staking-user)
            (ok true))
          error-result (err error-result))))))

;; Releases locked collateral after time-lock expiration
(define-public (release-collateral (amount-to-withdraw uint))
  (begin
    (asserts! (> amount-to-withdraw u0) (err ERR-INVALID-PARAMETER))
    
    (let
      (
        (withdrawing-user tx-sender)
        (collateral-info (default-to { staked-tokens: u0, release-block-height: u0 }
                                 (map-get? user-collateral-deposits { user: withdrawing-user })))
        (current-block (fetch-current-block-height))
        (remaining-collateral (- (get staked-tokens collateral-info) amount-to-withdraw))
      )
      (begin
        (asserts! (not (check-suspension-status withdrawing-user)) (err ERR-ACCOUNT-SUSPENDED))
        (asserts! (>= current-block (get release-block-height collateral-info)) (err ERR-TIMELOCK-ACTIVE))
        (asserts! (<= amount-to-withdraw (get staked-tokens collateral-info)) (err ERR-INSUFFICIENT-STAKE))
        (asserts! (or (is-eq remaining-collateral u0)
                     (>= remaining-collateral (var-get min-collateral-amount)))
                 (err ERR-INSUFFICIENT-STAKE))
        
        (try! (as-contract (stx-transfer? amount-to-withdraw (as-contract tx-sender) withdrawing-user)))
        
        (map-set user-collateral-deposits
          { user: withdrawing-user }
          {
            staked-tokens: remaining-collateral,
            release-block-height: (if (is-eq remaining-collateral u0) u0 (get release-block-height collateral-info))
          })
        
        (store-updated-reputation withdrawing-user)
        (ok true)))))

;; Allows qualified users to validate other participants with reputation-weighted endorsements
(define-public (validate-peer (target-user principal))
  (begin
    (asserts! (not (is-eq target-user (as-contract tx-sender))) (err ERR-INVALID-PRINCIPAL))
    (asserts! (not (check-suspension-status target-user)) (err ERR-ACCOUNT-SUSPENDED))
    
    (let
      (
        (validating-user tx-sender)
        (validator-collateral (default-to { staked-tokens: u0, release-block-height: u0 }
                                   (map-get? user-collateral-deposits { user: validating-user })))
        (validator-reputation (compute-current-reputation validating-user))
        (current-block (fetch-current-block-height))
        (target-validation-data (default-to { endorsement-count: u0, most-recent-endorsement-block: u0 }
                                        (map-get? user-validation-records { user: target-user })))
        (existing-validation (default-to { validation-block-height: u0, endorser-reputation-weight: u0 }
                                        (map-get? peer-validation-ledger
                                                 { endorser: validating-user, endorsed-user: target-user })))
      )
      (begin
        (asserts! (not (is-eq validating-user target-user)) (err ERR-SELF-ENDORSEMENT-FORBIDDEN))
        (asserts! (>= (get staked-tokens validator-collateral) (var-get min-collateral-amount)) (err ERR-INSUFFICIENT-STAKE))
        (asserts! (not (check-suspension-status validating-user)) (err ERR-ACCOUNT-SUSPENDED))
        (asserts! (or (is-eq (get validation-block-height existing-validation) u0)
                     (>= current-block (+ (get validation-block-height existing-validation)
                                         (var-get blocks-between-endorsements))))
                 (err ERR-TIMELOCK-ACTIVE))
        
        (let
          ((validation-strength (/ validator-reputation reputation-calculation-precision)))
          
          (map-set peer-validation-ledger
            { endorser: validating-user, endorsed-user: target-user }
            { validation-block-height: current-block, endorser-reputation-weight: validation-strength })
          
          (match (checked-addition (get endorsement-count target-validation-data) u1)
            incremented-count (begin
              (map-set user-validation-records
                { user: target-user }
                { endorsement-count: incremented-count, most-recent-endorsement-block: current-block })
              
              (store-updated-reputation target-user)
              (ok true))
            error-result (err error-result)))))))

;; Verifies if a user meets all requirements for verified status
(define-read-only (check-verification-status (user principal))
  (let
    (
      (validation-info (default-to { endorsement-count: u0, most-recent-endorsement-block: u0 }
                                   (map-get? user-validation-records { user: user })))
      (collateral-info (default-to { staked-tokens: u0, release-block-height: u0 }
                              (map-get? user-collateral-deposits { user: user })))
      (current-block (fetch-current-block-height))
      (activity-cutoff-block (if (>= current-block (var-get verification-validity-period))
                            (- current-block (var-get verification-validity-period))
                            u0))
      (meets-endorsement-threshold (>= (get endorsement-count validation-info) (var-get required-endorsement-count)))
      (meets-collateral-requirement (>= (get staked-tokens collateral-info) (var-get min-collateral-amount)))
      (has-recent-validation-activity (>= (get most-recent-endorsement-block validation-info) activity-cutoff-block))
      (account-in-good-standing (not (check-suspension-status user)))
    )
    (and meets-endorsement-threshold meets-collateral-requirement has-recent-validation-activity account-in-good-standing)))

;; Retrieves the computed reputation score for any user
(define-read-only (fetch-user-reputation (user principal))
  (compute-current-reputation user))

;; Retrieves collateral information for a specified user
(define-read-only (fetch-user-collateral (user principal))
  (default-to { staked-tokens: u0, release-block-height: u0 }
              (map-get? user-collateral-deposits { user: user })))

;; Returns the protocol's minimum endorsement requirement
(define-read-only (fetch-endorsement-threshold)
  (var-get required-endorsement-count))

;; Checks if a specific user account is currently suspended
(define-read-only (check-user-suspension (user principal))
  (if (check-suspension-status user)
      (get currently-suspended (unwrap-panic (map-get? account-suspension-registry { flagged-user: user })))
      false))

;; Retrieves validation statistics for a user
(define-read-only (fetch-user-validations (user principal))
  (default-to { endorsement-count: u0, most-recent-endorsement-block: u0 }
              (map-get? user-validation-records { user: user })))

;; Forces reputation recalculation for any participant
(define-public (recalculate-reputation (target-user principal))
  (begin
    (asserts! (not (is-eq target-user (as-contract tx-sender))) (err ERR-INVALID-PRINCIPAL))
    (asserts! (not (check-suspension-status target-user)) (err ERR-ACCOUNT-SUSPENDED))
    
    (ok (store-updated-reputation target-user))))

;; Modifies the minimum endorsement count required for verification
(define-public (update-endorsement-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender (var-get admin-address)) (err ERR-UNAUTHORIZED-ACCESS))
    (asserts! (> new-threshold u0) (err ERR-INVALID-PARAMETER))
    (var-set required-endorsement-count new-threshold)
    (ok true)))

;; Adjusts the minimum collateral requirement for participation
(define-public (update-collateral-requirement (new-minimum uint))
  (begin
    (asserts! (is-eq tx-sender (var-get admin-address)) (err ERR-UNAUTHORIZED-ACCESS))
    (asserts! (> new-minimum u0) (err ERR-INVALID-PARAMETER))
    (var-set min-collateral-amount new-minimum)
    (ok true)))

;; Modifies the daily reputation decay percentage
(define-public (update-decay-rate (new-decay-percentage uint))
  (begin
    (asserts! (is-eq tx-sender (var-get admin-address)) (err ERR-UNAUTHORIZED-ACCESS))
    (asserts! (<= new-decay-percentage u100) (err ERR-INVALID-PARAMETER))
    (var-set daily-reputation-decay-rate new-decay-percentage)
    (ok true)))

;; Flags a user account as suspended with violation documentation
(define-public (flag-user-account (target-user principal) (violation-reason (string-utf8 100)))
  (begin
    (asserts! (is-eq tx-sender (var-get admin-address)) (err ERR-UNAUTHORIZED-ACCESS))
    (asserts! (not (is-eq target-user (var-get admin-address))) (err ERR-INVALID-PARAMETER))
    (asserts! (not (is-eq target-user (as-contract tx-sender))) (err ERR-INVALID-PRINCIPAL))
    (asserts! (> (len violation-reason) u0) (err ERR-INVALID-TEXT-INPUT))
    
    (map-set account-suspension-registry
      { flagged-user: target-user }
      { currently-suspended: true, violation-description: violation-reason })
    (ok true)))

;; Restores a suspended account to active status
(define-public (restore-user-account (target-user principal))
  (begin
    (asserts! (is-eq tx-sender (var-get admin-address)) (err ERR-UNAUTHORIZED-ACCESS))
    (asserts! (not (is-eq target-user (as-contract tx-sender))) (err ERR-INVALID-PRINCIPAL))
    (asserts! (check-suspension-status target-user) (err ERR-INVALID-PARAMETER))
    
    (map-delete account-suspension-registry { flagged-user: target-user })
    (ok true)))

;; Delegates administrative privileges to a new address
(define-public (delegate-admin-rights (successor-address principal))
  (begin
    (asserts! (is-eq tx-sender (var-get admin-address)) (err ERR-UNAUTHORIZED-ACCESS))
    (asserts! (not (is-eq successor-address tx-sender)) (err ERR-INVALID-PARAMETER))
    (asserts! (not (is-eq successor-address (as-contract tx-sender))) (err ERR-INVALID-PRINCIPAL))
    
    (var-set admin-address successor-address)
    (ok true)))

;; Enables high-reputation users to report protocol violations
(define-public (submit-violation-report (suspicious-user principal) (supporting-evidence (string-utf8 500)))
  (begin
    (asserts! (not (is-eq suspicious-user (as-contract tx-sender))) (err ERR-INVALID-PRINCIPAL))
    (asserts! (> (len supporting-evidence) u0) (err ERR-INVALID-TEXT-INPUT))
    (asserts! (not (check-suspension-status suspicious-user)) (err ERR-ACCOUNT-SUSPENDED))
    
    (let
      (
        (reporting-user tx-sender)
        (reporter-collateral (default-to { staked-tokens: u0, release-block-height: u0 }
                                   (map-get? user-collateral-deposits { user: reporting-user })))
        (reporter-reputation (compute-current-reputation reporting-user))
      )
      (begin
        (asserts! (not (check-suspension-status reporting-user)) (err ERR-ACCOUNT-SUSPENDED))
        (asserts! (>= (get staked-tokens reporter-collateral) (var-get min-collateral-amount)) (err ERR-INSUFFICIENT-STAKE))
        (asserts! (>= reporter-reputation min-reporter-reputation-threshold) (err ERR-REPUTATION-TOO-LOW))
        
        (print {
          event-type: "violation-report-submitted",
          reporter: reporting-user,
          reported-user: suspicious-user,
          evidence: supporting-evidence,
          block-height: (fetch-current-block-height)
        })
        (ok true)))))

;; Facilitates collateral transfer between verified participants
(define-public (transfer-collateral (recipient-user principal) (transfer-quantity uint))
  (begin
    (asserts! (> transfer-quantity u0) (err ERR-INVALID-PARAMETER))
    (asserts! (not (is-eq recipient-user (as-contract tx-sender))) (err ERR-INVALID-PRINCIPAL))
    (asserts! (not (check-suspension-status recipient-user)) (err ERR-ACCOUNT-SUSPENDED))
    
    (let
      (
        (sending-user tx-sender)
        (sender-collateral (default-to { staked-tokens: u0, release-block-height: u0 }
                                 (map-get? user-collateral-deposits { user: sending-user })))
        (recipient-collateral (default-to { staked-tokens: u0, release-block-height: u0 }
                                    (map-get? user-collateral-deposits { user: recipient-user })))
        (sender-remaining-balance (- (get staked-tokens sender-collateral) transfer-quantity))
      )
      (begin
        (asserts! (not (check-suspension-status sending-user)) (err ERR-ACCOUNT-SUSPENDED))
        (asserts! (<= transfer-quantity (get staked-tokens sender-collateral)) (err ERR-INSUFFICIENT-STAKE))
        (asserts! (or (is-eq sender-remaining-balance u0)
                     (>= sender-remaining-balance (var-get min-collateral-amount)))
                 (err ERR-INSUFFICIENT-STAKE))
        
        (map-set user-collateral-deposits
          { user: sending-user }
          {
            staked-tokens: sender-remaining-balance,
            release-block-height: (if (is-eq sender-remaining-balance u0) u0 (get release-block-height sender-collateral))
          })
        
        (match (checked-addition (get staked-tokens recipient-collateral) transfer-quantity)
          recipient-new-balance (begin
            (map-set user-collateral-deposits
              { user: recipient-user }
              {
                staked-tokens: recipient-new-balance,
                release-block-height: (if (> (get release-block-height recipient-collateral) (get release-block-height sender-collateral))
                                        (get release-block-height recipient-collateral)
                                        (get release-block-height sender-collateral))
              })
            
            (store-updated-reputation sending-user)
            (store-updated-reputation recipient-user)
            (ok true))
          error-result (err error-result))))))

;; Establishes initial protocol configuration with designated administrator
(define-public (bootstrap-protocol (initial-admin principal))
  (begin
    (asserts! (is-eq tx-sender (var-get admin-address)) (err ERR-UNAUTHORIZED-ACCESS))
    (asserts! (not (is-eq initial-admin tx-sender)) (err ERR-INVALID-PARAMETER))
    (asserts! (not (is-eq initial-admin (as-contract tx-sender))) (err ERR-INVALID-PRINCIPAL))
    
    (var-set admin-address initial-admin)
    (ok true)))