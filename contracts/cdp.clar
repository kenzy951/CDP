;; Nexus Collateral Protocol - A dynamic collateralized debt position system
;; with multi-asset collateral, automated liquidation, and risk-adjusted debt management

;; Constants
(define-constant protocol-administrator tx-sender)
(define-constant position-status-active u0)
(define-constant position-status-undercollateralized u1)
(define-constant position-status-liquidating u2)
(define-constant position-status-closed u3)
(define-constant position-status-defaulted u4)

;; Error constants
(define-constant ERROR_UNAUTHORIZED_LIQUIDATOR (err u100))
(define-constant ERROR_INVALID_POSITION_STATUS (err u101))
(define-constant ERROR_INSUFFICIENT_COLLATERAL (err u102))
(define-constant ERROR_POSITION_ALREADY_EXISTS (err u103))
(define-constant ERROR_POSITION_NOT_FOUND (err u104))
(define-constant ERROR_INVALID_ASSET_INDEX (err u105))
(define-constant ERROR_INVALID_INPUT (err u106))
(define-constant ERROR_INVALID_LIQUIDATOR_ADDRESS (err u107))
(define-constant ERROR_INVALID_COLLATERAL_CONFIG (err u108))

;; Data structures
(define-map position-registry
    { position-id: uint }
    {
        liquidator-address: principal,
        borrower-address: principal,
        debt-amount: uint,
        position-status: uint,
        creation-block: uint,
        liquidation-deadline: uint,
        grace-period: uint,
        collateral-portfolio: (list 5 {
            asset-type: (string-utf8 50),
            collateral-amount: uint,
            liquidation-executed: bool
        })
    }
)

(define-map collateral-vault
    { position-id: uint }
    { locked-collateral-value: uint }
)

(define-map liquidation-proceedings
    { position-id: uint }
    {
        liquidation-reason: (string-utf8 200),
        liquidator-initiator: principal,
        administrator-decision: (optional (string-utf8 200))
    }
)

;; Read-only functions
(define-read-only (get-position-details (position-id uint))
    (map-get? position-registry { position-id: position-id })
)

(define-read-only (get-collateral-value (position-id uint))
    (default-to { locked-collateral-value: u0 }
        (map-get? collateral-vault { position-id: position-id })
    )
)

(define-read-only (get-liquidation-details (position-id uint))
    (map-get? liquidation-proceedings { position-id: position-id })
)

;; Private functions
(define-private (verify-position-stakeholder (position-id uint))
    (let ((position-data (unwrap! (get-position-details position-id) false)))
        (or
            (is-eq tx-sender protocol-administrator)
            (is-eq tx-sender (get liquidator-address position-data))
            (is-eq tx-sender (get borrower-address position-data))
        )
    )
)

(define-private (asset-liquidated? (asset {
    asset-type: (string-utf8 50),
    collateral-amount: uint,
    liquidation-executed: bool
}))
    (get liquidation-executed asset))

(define-private (verify-complete-liquidation (collateral-portfolio (list 5 {
        asset-type: (string-utf8 50),
        collateral-amount: uint,
        liquidation-executed: bool
    })))
    (and
        (asset-liquidated? (unwrap-panic (element-at collateral-portfolio u0)))
        (asset-liquidated? (unwrap-panic (element-at collateral-portfolio u1)))
        (asset-liquidated? (unwrap-panic (element-at collateral-portfolio u2)))
        (asset-liquidated? (unwrap-panic (element-at collateral-portfolio u3)))
        (asset-liquidated? (unwrap-panic (element-at collateral-portfolio u4)))
    )
)

(define-private (validate-liquidator-address (liquidator principal))
    (and 
        (not (is-eq liquidator tx-sender))  ;; Liquidator cannot be the borrower
        (not (is-eq liquidator protocol-administrator))  ;; Liquidator cannot be the protocol administrator
        (not (is-eq liquidator (as-contract tx-sender)))  ;; Liquidator cannot be the contract itself
    )
)

(define-private (validate-collateral-configuration (portfolio (list 5 {
        asset-type: (string-utf8 50),
        collateral-amount: uint,
        liquidation-executed: bool
    })) 
    (debt-amount uint))
    (let ((total-collateral-amounts (+ 
            (get collateral-amount (unwrap-panic (element-at portfolio u0)))
            (get collateral-amount (unwrap-panic (element-at portfolio u1)))
            (get collateral-amount (unwrap-panic (element-at portfolio u2)))
            (get collateral-amount (unwrap-panic (element-at portfolio u3)))
            (get collateral-amount (unwrap-panic (element-at portfolio u4)))
        )))
        (and 
            (>= total-collateral-amounts (* debt-amount u150))  ;; Minimum 150% collateralization
            (> debt-amount u0)  ;; Debt must be positive
            ;; Validate asset types are provided
            (> (len (get asset-type (unwrap-panic (element-at portfolio u0)))) u0)
            (> (len (get asset-type (unwrap-panic (element-at portfolio u1)))) u0)
            (> (len (get asset-type (unwrap-panic (element-at portfolio u2)))) u0)
            (> (len (get asset-type (unwrap-panic (element-at portfolio u3)))) u0)
            (> (len (get asset-type (unwrap-panic (element-at portfolio u4)))) u0)
        )
    )
)

(define-private (update-asset-liquidation-at-index 
    (asset {
        asset-type: (string-utf8 50),
        collateral-amount: uint,
        liquidation-executed: bool
    })
    (target-index uint)
    (index uint))
    {
        asset-type: (get asset-type asset),
        collateral-amount: (get collateral-amount asset),
        liquidation-executed: (if (is-eq index target-index) 
                                true 
                                (get liquidation-executed asset))
    }
)

;; Public functions
(define-public (establish-debt-position (position-id uint) 
                           (liquidator-address principal)
                           (debt-amount uint)
                           (liquidation-period uint)
                           (collateral-portfolio (list 5 {
                               asset-type: (string-utf8 50),
                               collateral-amount: uint,
                               liquidation-executed: bool
                           })))
    (let ((current-block block-height))
        (asserts! (is-none (get-position-details position-id)) ERROR_POSITION_ALREADY_EXISTS)
        (asserts! (> debt-amount u0) ERROR_INSUFFICIENT_COLLATERAL)
        (asserts! (> liquidation-period u0) ERROR_INVALID_INPUT)
        (asserts! (validate-liquidator-address liquidator-address) ERROR_INVALID_LIQUIDATOR_ADDRESS)
        (asserts! (validate-collateral-configuration collateral-portfolio debt-amount) ERROR_INVALID_COLLATERAL_CONFIG)
        
        (map-set position-registry
            { position-id: position-id }
            {
                liquidator-address: liquidator-address,
                borrower-address: tx-sender,
                debt-amount: debt-amount,
                position-status: position-status-active,
                creation-block: current-block,
                liquidation-deadline: (+ current-block liquidation-period),
                grace-period: (+ (+ current-block liquidation-period) u144), ;; ~1 day grace period
                collateral-portfolio: collateral-portfolio
            }
        )
        
        (map-set collateral-vault
            { position-id: position-id }
            { locked-collateral-value: u0 }
        )
        
        (ok true)
    )
)

(define-public (deposit-collateral-security (position-id uint) (collateral-value uint))
    (let ((position-data (unwrap! (get-position-details position-id) ERROR_POSITION_NOT_FOUND))
          (current-vault-balance (get locked-collateral-value (get-collateral-value position-id))))
        
        (asserts! (is-eq tx-sender (get borrower-address position-data)) ERROR_UNAUTHORIZED_LIQUIDATOR)
        (asserts! (is-eq (get position-status position-data) position-status-active) ERROR_INVALID_POSITION_STATUS)
        (asserts! (> collateral-value u0) ERROR_INVALID_INPUT)
        
        (try! (stx-transfer? collateral-value tx-sender (as-contract tx-sender)))
        
        (let ((new-vault-balance (+ current-vault-balance collateral-value)))
            (map-set collateral-vault
                { position-id: position-id }
                { locked-collateral-value: new-vault-balance }
            )
            
            ;; Check if position becomes undercollateralized
            (if (< new-vault-balance (* (get debt-amount position-data) u130)) ;; 130% threshold
                (map-set position-registry
                    { position-id: position-id }
                    (merge position-data { position-status: position-status-undercollateralized })
                )
                true
            )
            
            (ok true)
        )
    )
)

(define-public (execute-asset-liquidation (position-id uint) (asset-index uint))
    (let ((position-data (unwrap! (get-position-details position-id) ERROR_POSITION_NOT_FOUND)))
        (asserts! (is-eq tx-sender (get liquidator-address position-data)) ERROR_UNAUTHORIZED_LIQUIDATOR)
        (asserts! (or 
            (is-eq (get position-status position-data) position-status-undercollateralized)
            (is-eq (get position-status position-data) position-status-liquidating)
        ) ERROR_INVALID_POSITION_STATUS)
        (asserts! (< asset-index (len (get collateral-portfolio position-data))) ERROR_INVALID_ASSET_INDEX)
        
        (let ((portfolio (get collateral-portfolio position-data))
              (updated-collateral-portfolio 
                (list 
                    (update-asset-liquidation-at-index (unwrap-panic (element-at portfolio u0)) asset-index u0)
                    (update-asset-liquidation-at-index (unwrap-panic (element-at portfolio u1)) asset-index u1)
                    (update-asset-liquidation-at-index (unwrap-panic (element-at portfolio u2)) asset-index u2)
                    (update-asset-liquidation-at-index (unwrap-panic (element-at portfolio u3)) asset-index u3)
                    (update-asset-liquidation-at-index (unwrap-panic (element-at portfolio u4)) asset-index u4)
                )))
            
            (map-set position-registry
                { position-id: position-id }
                (merge position-data { 
                    collateral-portfolio: updated-collateral-portfolio,
                    position-status: position-status-liquidating 
                })
            )
            
            (if (verify-complete-liquidation updated-collateral-portfolio)
                (map-set position-registry
                    { position-id: position-id }
                    (merge position-data { 
                        position-status: position-status-closed,
                        collateral-portfolio: updated-collateral-portfolio 
                    })
                )
                true
            )
            
            (ok true)
        )
    )
)

(define-public (distribute-liquidation-proceeds (position-id uint))
    (let ((position-data (unwrap! (get-position-details position-id) ERROR_POSITION_NOT_FOUND))
          (vault-data (get-collateral-value position-id)))
        
        (asserts! (is-eq tx-sender (get borrower-address position-data)) ERROR_UNAUTHORIZED_LIQUIDATOR)
        (asserts! (is-eq (get position-status position-data) position-status-closed) ERROR_INVALID_POSITION_STATUS)
        
        (let ((liquidation-proceeds (get locked-collateral-value vault-data))
              (debt-repayment (get debt-amount position-data))
              (borrower-surplus (if (> liquidation-proceeds debt-repayment)
                                  (- liquidation-proceeds debt-repayment)
                                  u0)))
            
            ;; Transfer debt repayment to liquidator
            (if (> debt-repayment u0)
                (try! (as-contract (stx-transfer? 
                    (if (<= liquidation-proceeds debt-repayment)
                        liquidation-proceeds
                        debt-repayment)
                    (as-contract tx-sender)
                    (get liquidator-address position-data)
                )))
                true
            )
            
            ;; Transfer surplus back to borrower
            (if (> borrower-surplus u0)
                (try! (as-contract (stx-transfer? 
                    borrower-surplus
                    (as-contract tx-sender)
                    (get borrower-address position-data)
                )))
                true
            )
            
            (map-set collateral-vault
                { position-id: position-id }
                { locked-collateral-value: u0 }
            )
            
            (ok true)
        )
    )
)

(define-public (initiate-liquidation-challenge (position-id uint) (liquidation-reason (string-utf8 200)))
    (let ((position-data (unwrap! (get-position-details position-id) ERROR_POSITION_NOT_FOUND)))
        (asserts! (verify-position-stakeholder position-id) ERROR_UNAUTHORIZED_LIQUIDATOR)
        (asserts! (< block-height (get grace-period position-data)) ERROR_INVALID_POSITION_STATUS)
        (asserts! (> (len liquidation-reason) u0) ERROR_INVALID_INPUT)
        
        (map-set liquidation-proceedings
            { position-id: position-id }
            {
                liquidation-reason: liquidation-reason,
                liquidator-initiator: tx-sender,
                administrator-decision: none
            }
        )
        
        (map-set position-registry
            { position-id: position-id }
            (merge position-data { position-status: position-status-defaulted })
        )
        
        (ok true)
    )
)

(define-public (issue-administrator-resolution (position-id uint) 
                                  (resolution-details (string-utf8 200))
                                  (borrower-recovery-percentage uint))
    (let ((position-data (unwrap! (get-position-details position-id) ERROR_POSITION_NOT_FOUND))
          (vault-data (get-collateral-value position-id)))
        
        (asserts! (is-eq tx-sender protocol-administrator) ERROR_UNAUTHORIZED_LIQUIDATOR)
        (asserts! (is-eq (get position-status position-data) position-status-defaulted) ERROR_INVALID_POSITION_STATUS)
        (asserts! (<= borrower-recovery-percentage u100) ERROR_INVALID_INPUT)
        (asserts! (> (len resolution-details) u0) ERROR_INVALID_INPUT)
        
        (let ((borrower-recovery-amount (/ (* (get locked-collateral-value vault-data) borrower-recovery-percentage) u100))
              (liquidator-compensation (- (get locked-collateral-value vault-data) borrower-recovery-amount)))
            
            ;; Process borrower recovery
            (if (> borrower-recovery-amount u0)
                (try! (as-contract (stx-transfer? 
                    borrower-recovery-amount
                    (as-contract tx-sender)
                    (get borrower-address position-data)
                )))
                true
            )
            
            ;; Process liquidator compensation
            (if (> liquidator-compensation u0)
                (try! (as-contract (stx-transfer? 
                    liquidator-compensation
                    (as-contract tx-sender)
                    (get liquidator-address position-data)
                )))
                true
            )
            
            ;; Update liquidation resolution
            (let ((liquidation-data (unwrap! (get-liquidation-details position-id) ERROR_POSITION_NOT_FOUND)))
                (map-set liquidation-proceedings
                    { position-id: position-id }
                    (merge liquidation-data { administrator-decision: (some resolution-details) })
                )
            )
            
            ;; Clear vault and update status
            (map-set collateral-vault
                { position-id: position-id }
                { locked-collateral-value: u0 }
            )
            
            (map-set position-registry
                { position-id: position-id }
                (merge position-data { position-status: position-status-closed })
            )
            
            (ok true)
        )
    )
)

(define-public (close-healthy-position (position-id uint))
    (let ((position-data (unwrap! (get-position-details position-id) ERROR_POSITION_NOT_FOUND))
          (vault-data (get-collateral-value position-id)))
        
        (asserts! (verify-position-stakeholder position-id) ERROR_UNAUTHORIZED_LIQUIDATOR)
        (asserts! (is-eq (get position-status position-data) position-status-active) ERROR_INVALID_POSITION_STATUS)
        
        ;; Return collateral to borrower (minus debt if applicable)
        (let ((net-collateral (get locked-collateral-value vault-data)))
            (if (> net-collateral u0)
                (try! (as-contract (stx-transfer? 
                    net-collateral
                    (as-contract tx-sender)
                    (get borrower-address position-data)
                )))
                true
            )
        )
        
        (map-set collateral-vault
            { position-id: position-id }
            { locked-collateral-value: u0 }
        )
        
        (map-set position-registry
            { position-id: position-id }
            (merge position-data { position-status: position-status-closed })
        )
        
        (ok true)
    )
)