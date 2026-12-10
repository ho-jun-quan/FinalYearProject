# CarCare Unified Database Guide (Supabase / PostgreSQL)

This document explains how to set up the unified Supabase PostgreSQL database for both the **Flutter Mobile App (Customer Client)** and the **Vue.js + Node.js Workshop Portal**.

---

## 1. Architecture Overview (Master Class Diagram Mapping)

The database schema directly maps every entity, attribute, relationship, and constraint from the Master UML Class Diagram:

```text
[User (Driver)] 1 ──owns──> 1..* [Vehicle]
       │                               ├──has──> 1..* [ServiceInterval]
       │                               └──generates──> 0..* [DiagnosticTroubleCode]
       │                                                    │
       └──books──> 0..* [ServiceAppointment] <─────────────┘ (Pre-Arrival Telemetry)
                               │   ▲
                     assigns 0..*  │ inherits
                               │   │
                   [StaffAccount]  [EmergencyAppointment]
                   (Admin, Foreman, Mechanic)
                               │
                       1..* belongs to
                               │
                               ▼
                       [WorkshopProfile]
                               │
       [ServiceAppointment] 1 ──has──> 1 [DiagnosticChecklist]
                                             │
                                             └──has──> 1..* [ServiceTask]
```

### Table Reference

| Table Name | Entity in Diagram | Description & Key Fields |
| :--- | :--- | :--- |
| **`users`** | `User` | Driver accounts (`userID`, `email`, `password`, `status`). |
| **`vehicles`** | `Vehicle` | Registered cars (`vehicleID`, `userID`, `licensePlateNo`, `make`, `model`, `modelYear`, `mileage`, `telemetry: JSONB`). |
| **`service_intervals`** | `ServiceInterval` | Component thresholds (`componentID`, `vehicleID`, `componentName`, `mileageThreshold`, `timeThreshold`). |
| **`diagnostic_trouble_codes`** | `DiagnosticTroubleCode`| Vehicle DTCs (`dtcID`, `vehicleID`, `code`, `severityLevel`, `isResolved`). |
| **`workshop_profiles`** | `WorkshopProfile` | Workshop entities (`workshopID`, `businessName`, `regNumber`, `email`, `address`, `accountStatus`). |
| **`staff_accounts`** | `StaffAccount` | Workshop users (`staffID`, `workshopID`, `name`, `email`, `password`, `role`, `verificationToken`, `tokenExpiry`). |
| **`service_appointments`** | `ServiceAppointment` | Routine bookings (`appointmentID`, `workshopID`, `userID`, `vehicleID`, `assignedMechanicID`, `dateTime`, `status`). |
| **`emergency_appointments`**| `EmergencyAppointment` | SOS dispatches (`appointmentID`, `transportMethod`, `customerETA`, `faultCode`, `bayNumber`, `emergencyStatus`). |
| **`diagnostic_checklists`** | `DiagnosticChecklist` | Diagnostic task checklists (`checklistID`, `appointmentID`, `completionStatus`). |
| **`service_tasks`** | `ServiceTask` | Individual checklist items (`taskID`, `checklistID`, `description`, `status`, `orderIndex`). |
| **`dtc_protocol_templates`**| Auxiliary Engine | Standard repair templates for automated checklist generation (`dtcCode`, `defaultTasks: JSONB`). |

---

## 2. Setting Up Supabase in 2 Minutes

### Step 1: Create a Free Project
1. Log in to [supabase.com](https://supabase.com) and click **"New Project"**.
2. Select your organization, give it a name (e.g., `carcare-db`), set a database password, and choose a region (e.g., Singapore `ap-southeast-1` for Malaysia / Southeast Asia low latency).

### Step 2: Run the Master Schema Migration
1. In your Supabase Dashboard, open the **SQL Editor** (terminal icon on left menu).
2. Click **"New query"**.
3. Open [`database/supabase_master_schema.sql`](./supabase_master_schema.sql), copy its entire contents, paste into the SQL editor, and click **"Run"**.
4. **Result**: All 11 tables, foreign key constraints, indexes, automated `updatedAt` triggers, and Realtime publications are created.

### Step 3: Seed Sample Data
1. Open a new query in the **SQL Editor**.
2. Copy and paste the contents of [`database/supabase_seed.sql`](./supabase_seed.sql) and click **"Run"**.
3. **Result**: Automatically populates realistic test drivers, vehicles, service intervals, DTC fault codes, workshops, staff accounts, service appointments, emergency SOS walk-ins, and diagnostic checklists.

---

## 3. How to Connect Each Client

### A. For Your Teammate (Flutter Mobile App)

1. Add the Supabase dependency to `pubspec.yaml`:
   ```yaml
   dependencies:
     supabase_flutter: ^2.8.0
   ```
2. Initialize in `main.dart`:
   ```dart
   import 'package:supabase_flutter/supabase_flutter.dart';

   void main() async {
     WidgetsFlutterBinding.ensureInitialized();
     await Supabase.initialize(
       url: 'https://[YOUR-PROJECT-REF].supabase.co',
       anonKey: '[YOUR-SUPABASE-ANON-KEY]',
     );
     runApp(const MyApp());
   }
   ```
3. Example query in Flutter:
   ```dart
   final supabase = Supabase.instance.client;

   // Fetch user vehicles with live service intervals
   final vehicles = await supabase
       .from('vehicles')
       .select('*, service_intervals(*), diagnostic_trouble_codes(*)')
       .eq('userID', currentUserID);

   // Trigger an Emergency SOS
   await supabase.from('service_appointments').insert({
     'workshopID': selectedWorkshopID,
     'userID': currentUserID,
     'vehicleID': vehicleID,
     'dateTime': DateTime.now().toIso8601String(),
     'status': 0, // Pending Approval
     'notes': 'EMERGENCY SOS: Engine misfire',
   });
   ```

---

### B. For You (Node.js Backend & Workshop Portal)

1. Go to Supabase **Project Settings (⚙️) &rarr; API**.
2. Under **Project URL**, copy the URL.
3. Under **Project API keys**, copy the **`anon` `public`** key (or `service_role` key).
4. Paste them into [`backend/.env`](../backend/.env):
   ```env
   SUPABASE_URL="https://[YOUR-PROJECT-REF].supabase.co"
   SUPABASE_ANON_KEY="[YOUR-ANON-KEY]"
   SUPABASE_SERVICE_ROLE_KEY="[YOUR-SERVICE-ROLE-KEY]"
   ```
5. Start your server:
   ```powershell
   cd backend
   npm.cmd run dev
   ```
   The backend will connect via the official `@supabase/supabase-js` client and log:
   ```text
   ✅ Supabase PostgreSQL Database connected successfully.
   🚀 CarCare Backend Server running on http://localhost:5000
   ```
   *(If you run offline without Supabase credentials, it automatically runs in seamless local mock mode with full pre-seeded test data).*
