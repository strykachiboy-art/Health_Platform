# 🚑 AMBULANCE EMERGENCY CALL & TELE-TRIAGE COMMUNICATIONS MASTER PLAN
### Enterprise Pre-Arrival Voice Communications & Rust-Powered Emergency Call Engine

**Author:** Senior Healthcare Systems Architect  
**Target System:** Clinic System Pro — Emergency Transport & Tele-Triage  
**Core Dependencies:** `app/modules/ambulance`, `app/modules/chat` (`CHAT-B` + `CHAT-R`), Rust WebRTC SFU (`backend/rust`), Flutter `mobile/lib/features/ambulance`  

---

## 📌 1. Executive Vision & Operational Objectives

Modern hospital emergency departments cannot rely solely on static GPS coordinates. During emergency transport, paramedics require **instant, hands-free verbal communication** with ER physicians to receive pre-arrival medical orders, give trauma alerts, and clarify pickup gate/landmark directions.

This plan specifies a **100% focused Emergency Call Architecture** powered by a **Rust WebRTC SFU Media Plane (`CHAT-R`)** and Flask Chat Management System (`CHAT-B`). This infrastructure is dedicated exclusively to **Ambulance Pre-Arrival Tele-Triage Calls** and Emergency Fleet Communications.

---

## ⚡ 2. Why Rust Powering the Media Engine Delivers 0-Downtime

Powering the WebRTC media streaming engine in **Rust** is an **S-Tier architectural choice** for emergency healthcare systems:

1. **⚡ Zero Garbage Collection Pauses**:
   * Garbage collection sweeps in Python/Node/Java cause 100ms–500ms latency spikes and audio packet jitter.
   * Rust has **zero GC pauses**, ensuring crystal-clear, un-jittered audio packet delivery when paramedics give critical pre-arrival medical updates.
2. **🛡️ Absolute Memory Safety & Zero Crash Downtime**:
   * No null pointer exceptions, data races, or buffer overflows. The Rust WebRTC media service can run continuously for years without crashing or needing service restarts (**True 0-Downtime**).
3. **📉 High Concurrency with Minimal Overhead**:
   * A single Rust Tokio/WebRTC process handles thousands of concurrent voice/video channels using minimal CPU and ~25MB of RAM (vs 1GB+ in Node/Python).
4. **📶 Adaptive Cell Dead-Zone Codec Switching**:
   * Rust native Opus audio transcoding dynamically scales bitrates down to 12 kbps when ambulances move through weak 3G cellular towers.

---

## 🏗️ 3. High-Level Architecture & Call Flow

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                       AMBULANCE EMERGENCY CALL ARCHITECTURE                 │
├─────────────────────────────────────────────────────────────────────────────┤
│                                                                             │
│  [Paramedic / Driver] ───► 1-Tap Emergency Call Button                     │
│                                    │                                        │
│                                    ▼                                        │
│                    Flask API Control Plane (Python)                         │
│                    • Validates Trip & Active Crew Credentials              │
│                    • Issues Short-Lived Media Grant JWT                     │
│                                    │                                        │
│                                    ▼                                        │
│                        Redis / Socket.IO Signaling                          │
│                    • Delivers Emergency Call Ringing Event                  │
│                                    │                                        │
│          ┌─────────────────────────┴─────────────────────────┐              │
│          ▼                                                   ▼              │
│  [RUST WEBRTC SFU MEDIA PLANE (`CHAT-R`)]       [ER Trauma Desk / Doctor]   │
│  • Zero-GC low-latency audio transport          • Pre-Arrival Alert Banner  │
│  • Adaptive 12 kbps Opus 3G fallback            • Hands-Free Speaker Mode   │
│  • Verbal order audio audit log                 • Verbal Order Timestamp    │
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘
```

---

## 🚑 4. Complete Feature Set for Modern Hospital Ambulances

### A. 1-Tap Action Buttons (Flutter Mobile & Windows Workstation)
Located prominently at the top of `AmbulanceLifecycleScreen.dart` and `AmbulanceDispatchScreen.dart`:

1. 🔴 **`Call ER Trauma Doctor`**:
   * One-tap instant WebRTC audio call connecting the paramedic directly to the assigned ER Trauma Physician on duty.
2. 🔵 **`Call Fleet Dispatcher`**:
   * One-tap call to the Central Ambulance Dispatcher for vehicle/crew assistance or police/fire backup.
3. 🟢 **`Call Scene Requester / Patient`**:
   * Direct phone dialer trigger to contact the family or requester for gate access codes, landmark directions, or caller verification.

---

### B. Automatic Emergency Trip Call Room (`CHAT-B` + `CHAT-R` Integration)
* **Automatic Creation**: When an `AmbulanceTrip` reaches status `DISPATCHED` or `EN_ROUTE`, the backend automatically provisions a dedicated **Trip Call Room** (`room_id = "ambulance-trip-{trip_id}"`).
* **Auto-Assigned Call Members**:
  * Assigned Driver (`driver_id`)
  * Assigned Paramedic (`paramedic_id`)
  * Central Dispatcher (`ambulance_dispatcher`)
  * Assigned ER Duty Doctor / Trauma Nurse

---

### C. Pre-Arrival ER Banner & Tele-Triage Controls
* **ER Workstation Alert**: When the paramedic initiates a call, the ER Doctor’s Flutter dashboard displays a high-priority blinking alert banner:
  > **🚑 AMBULANCE #04 PRE-ARRIVAL CALL — ETA: 6 MINS**  
  > *Patient: 58M • Suspected STEMI / Chest Pain • Paramedic Calling...*  
  > **[ACCEPT CALL]** | **[DECLINE]** | **[OPEN ER BAY 2]**

* **Hands-Free & Bluetooth Headset Support**:
  * Paramedics performing CPR or applying IV lines can operate the call using Bluetooth earsets or vehicle speakerphone.

---

### D. Verbal Medical Order Logging & Safety Audit
* **Verbal Orders Verification**: When a doctor issues verbal orders during the call (e.g. *"Administer 0.5mg Epinephrine IM"*), the paramedic or ER nurse can click **`Log Verbal Order`** right on the call screen.
* **Cryptographic Audio Audit**: Call start/end timestamps and media session SHA-256 hashes are recorded in `core/audit` for HIPAA/legal compliance.

---

### E. Cellular Dead-Zone Fallback (Low-Bandwidth Adaptive Mode)
* **Opus Speech Codec (12 kbps)**: When driving through weak 3G or rural cellular dead-zones, the Rust WebRTC SFU automatically throttles bitrates down to 12 kbps Opus voice audio, prioritizing voice clarity over HD video.

---

## 🛠️ 5. Implementation Roadmap Checklist

### Phase 1: Backend Call Contracts (`backend/app/modules/ambulance`)
- [ ] Add `POST /api/v1/ambulance/trips/{id}/call-grant` to issue short-lived WebRTC media grant tokens for active trip crew.
- [ ] Add `POST /api/v1/ambulance/trips/{id}/verbal-order` to record verbal medical orders issued during calls.

### Phase 2: Rust WebRTC SFU Media Service (`backend/rust/emergency_call_sfu`)
- [ ] Implement Rust Tokio + `webrtc-rs` SFU service for zero-downtime audio streaming.
- [ ] Implement short-lived HMAC media grant verification on WebRTC peer connection join.

### Phase 3: Flutter Ambulance Call UI (`mobile/lib/features/ambulance`)
- [ ] Add 1-tap call action buttons to `AmbulanceLifecycleScreen.dart`.
- [ ] Add floating Call Overlay Widget with Mute, Speakerphone, and End Call controls.
- [ ] Add ER Pre-Arrival Call Banner to `AmbulanceDispatchScreen.dart`.

---

**End of Master Plan**
