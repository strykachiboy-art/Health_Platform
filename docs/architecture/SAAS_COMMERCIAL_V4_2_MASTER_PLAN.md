# 🏥 CLINIC SYSTEM PRO v4.2 — GLOBAL SAAS COMMERCIAL MASTER PLAN
### Enterprise Regional Pricing, Unit-Economic Branch Licensing & Commercial Approval Architecture

**Author:** Senior Healthcare Systems & Commercial Architect  
**Version:** V4.2 Remaster  
**Target System:** Clinic System Pro — Global Multi-Tenant Commercial Engine  
**Core Dependencies:** `app/modules/clinic` (`tenant_boundary.py`, `membership_service.py`), `app/modules/billing`, `app/modules/ai`, `mobile/lib/features/administration`  

---

## 📌 1. The New Subscription Philosophy

A SaaS subscription plan determines **what an organization is entitled to do**, NOT how many physical hospitals it can operate for free.

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                    V4.2 ENTERPRISE SAAS PRICING STRUCTURE                   │
├─────────────────────────────────────────────────────────────────────────────┤
│                                                                             │
│  [ Organization Base Subscription ]  ──►  Includes 1 Primary Location (HQ)  │
│                                                                             │
│  [ Additional Active Site 1 ]       ──►  Paid Location License              │
│  [ Additional Active Site 2 ]       ──►  Paid Location License              │
│  [ Additional Active Site N ]       ──►  Paid Location License              │
│                                                                             │
│  [ Metered Operational Services ]  ──►  AI Tokens · Storage · SMS/WhatsApp  │
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘
```

### Core Non-Negotiable Commercial Principles
1. **No Unlimited Free Clinic Creation**: Every additional operational site attracts its own recurring branch fee.
2. **Clinical Safety Is Never Paywalled**: Safety, encryption, access control, audit, break-glass emergency access, backups/recovery, and patient data continuity are **NEVER paywalled**.
3. **Subscriptions Control Capabilities, Not Clinical Rights**: Access = `authenticated_actor + active_membership + authorized_clinic + role + clinical_rules + entitlement`. No subscription plan grants clinical permissions to an unauthorized user.

---

## 📜 2. Remastered Subscription Plans

| Plan Tier | Included Base Scope | Expansion & Location Policy | Advanced Feature Entitlements |
|:---|:---|:---|:---|
| **Core** | **1 Primary Location** | 1 Additional Paid Location permitted (subject to approval) | Essential EHR, Consultations, LIS Lab, Pharmacy, Invoicing, Inventory, Basic Wards, Configurable AI/Storage allowances, Standard Support. |
| **Professional** | **1 Primary Location** | Multiple Paid Locations within an approved capacity ceiling | Everything in Core + Advanced Nursing, eMAR Barcode Verification, Advanced Clinical Orders, Ambulance Management & GPS Services, Advanced Analytics, Priority Support. |
| **Network** | **1 Primary Location** (or custom enterprise contract) | Contract-priced expansion with a defined capacity ceiling | Everything in Professional + Cross-clinic memberships, Consolidated Financial Reporting, Advanced HIE/FHIR, Enterprise SSO, Dedicated Account Manager. |

---

## 🌍 3. Global Regional Pricing Engine (PPP & Purchasing Power Parity)

To enable global adoption without pricing out regional hospitals in emerging economies:

### Regional Economic Market Indices

| Economic Market Tier | Illustrative Regional Pricing Index | Example Target Regions |
|:---|:---:|:---|
| **Emerging, Lower-Income Markets** | **35% – 45%** | Sub-Saharan Africa (Nigeria, Ghana, Kenya), Rural South Asia |
| **Developing Markets** | **45% – 65%** | Southeast Asia (Philippines, Indonesia), Latin America |
| **Established Middle-Income Markets** | **65% – 85%** | Eastern Europe, Middle East (non-GCC), Central America |
| **High-Income Markets** | **85% – 100%** | North America, Western Europe, GCC (UAE, Saudi Arabia) |
| **Specialized Enterprise Markets** | **Custom Contract** | Multi-national hospital networks |

### Regional Pricing Anti-Abuse Controls
* **Legal Verification**: Pricing is locked to verified legal organization registration and actual operating locations—not browser IP address or country dropdowns alone.
* **Multinational Branch Pricing**: Multinational hospital chains operating across countries receive country-specific branch pricing under a master enterprise agreement.
* **Price Locking**: Once an annual subscription is approved, its pricing version is locked for the agreed billing period.

---

## 📊 4. Unit-Economic Revenue & Cost Model

### Revenue Scaling Comparison (10 Subscribing Organizations)

| Network Scale | Old Flat-Fee Revenue | New V4.2 Paid-Branch Revenue | Additional ARR Generated |
|:---|:---:|:---:|:---:|
| **10 Orgs · 10 Clinics** | $9,990 / mo | **$9,990 / mo** | Baseline |
| **10 Orgs · 30 Clinics** | $9,990 / mo | **$19,970 / mo** | +$119,760 ARR |
| **10 Orgs · 50 Clinics** | $9,990 / mo | **$29,950 / mo** | +$239,520 ARR |
| **10 Orgs · 100 Clinics** | $9,990 / mo | **$54,900 / mo** | **+$538,920 ARR** |

### Gross Margin Stress-Testing (70% – 85% Target)
* Accounts for: PostgreSQL IOPS, Redis RAM, Celery workers, backups/restore drills, payment gateway fees, regulatory compliance, and support infrastructure.

---

## 🔐 5. Commercial Approval Workflow (No Accidental Purchases)

To prevent accidental multi-thousand dollar subscription charges:

```text
  1. Organization Registration  ──► Verify legal business details & operating country
  2. Plan Suitability Review    ──► Evaluate facility size, bed count & required modules
  3. Immutable Quotation        ──► Generate fixed quotation bound to exact version
  4. Customer Confirmation      ──► Authorized buyer confirms commercial commitment
  5. Platform Approval          ──► Rule-based (Core) or Manual (Pro/Network) review
  6. Secure Payment             ──► Verify payment against immutable quotation version
  7. Provisioning & Activation  ──► Environment provisioned; activation receipt issued
```

### Branch Status Lifecycle
`Draft` ➔ `Awaiting Approval` ➔ `Approved` ➔ `Payment Confirmed` ➔ `Provisioning` ➔ `Active` ➔ `Decommissioning` ➔ `Archived`

---

## 🛡️ 6. Metered Cost Protections & Facility Classifications

### Metered Resource Controls
* **AI Credits (`ai_usage_service.py`)**: Organization credit wallet, top-ups, and atomic reservation sub-ledgers.
* **Encrypted Medical Storage**: Pooled organization storage with configurable branch top-ups.
* **SMS & WhatsApp Messaging**: Destination-specific rates with prepaid credits.

### Facility Size Capacity Classification

| Facility Classification | Capacity & Pricing Approach |
|:---|:---|
| **Small Outpatient / Diagnostic Center** | Reduced site rate |
| **Standard Hospital** | Standard site rate |
| **Large Referral Hospital** | Enhanced capacity rate |
| **Teaching Hospital / Major Medical Center** | Assessed enterprise rate |

*(Note: Per-user account pricing is explicitly avoided to prevent dangerous credential sharing among staff).*

---

## 🖥️ 7. SaaS Platform Owner Command Center

SaaS owners receive complete commercial visibility without exposing patient PHI:
* **Global Commercial Dashboard**: Subscribed Orgs, Active Paid Locations, MRR, ARR, Pending Approvals, Regional Catalogues, Revenue Reconciliation, and AI Provider Costs.
* **Currency Isolation**: Preserves original transaction amounts, currency codes, rate snapshots, and settlement amounts (never blindly sums NGN, EUR, GBP, and USD).

---

## 🛠️ 8. Expansion of Roadmap Stages S1 – S6

* **S1 — Tenant Trust**: Commercial roles, approval authority, regional organization identity, and support isolation.
* **S2 — Commercial Engine**: Base license, paid branches, regional prices, plan approval, metering, capacity ceilings, and quotations.
* **S3 — Customer Control Plane**: Plan recommendation, checkout, approval center, usage budgets, provider dashboard, and customer success.
* **S4 — Migration Activation**: Regional White Glove pricing, implementation quotations, and signed migration scope.
* **S5 — Network & Resilience**: Billing races, multinational branch pricing, resource limits, revenue reconciliation, and support security.
* **S6 — Pilot & Launch**: Actual unit economics, regional pricing validation, customer satisfaction, and controlled expansion.

---

**End of Master Plan V4.2**
