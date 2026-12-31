# Logic Layer

Business logic, services, workflows, external integrations.

## Overview

- **Routes**: `web_routes.py` (HTML pages), `api_routes.py` (JSON endpoints)
- **Auth**: Flask-Login session management
- **Services**: Modular logic in dedicated files
- **External**: thesession.org API, SendGrid email

## Components

### [Authentication](auth.md)
User registration, login, password reset, email verification

### [Session Management](session-logic.md)
Automatic instance creation, recurrence pattern handling

### [Tune Services](tune-logic.md)
Search, linking to thesession.org, popularity tracking, alias management

### [Attendance System](attendance.md)
Check-in workflows, role-based permissions, instrument tracking (Feature 001)

### [External APIs](external-apis.md)
thesession.org integration, SendGrid email service

### [Active Sessions](active-sessions.md)
Real-time tracking of currently happening sessions (see also [Active Sessions Cron](../services/active-sessions-cron.md))

### [Live Logging](live-logging.md)
Real-time multi-user session logging — incremental ops, SSE down / POST up, `session_event` feed, presence/typing (Feature 024; see also the [Streaming Service](../services/README.md))

### [App Builds](app-builds.md)
Which build of the iPhone and Android apps is the newest, and the cutoff below which the server answers 426 (`clients.json`, `clients.py`)

### [Offline Support](offline.md)
How the main app works without a connection — root service worker, the `/api/offline/bundle` local mirror, the tune-list write op-queue, the connection indicator, and background warm-up (the live logger has its own separate offline model)

## Key Locations

- `web_routes.py` - All HTML page handlers
- `api_routes.py` - All JSON API endpoints
- `auth.py` - User model and auth logic
- `session_instance_auto_create.py` - Recurrence handling
- `active_session_manager.py` - Active session tracking
- `api_person_tune_routes.py` - Person/tune relationship endpoints
- `live_logging_routes.py` - Live-logging referee op endpoints (Feature 024)
- `streaming/service.py` - Async SSE streaming sidecar (Feature 024)
- `static/service-worker.js` - Root `/sw.js` offline worker; `static/js/offline_data.js`, `mytunes_offline.js`, `connection_status.js`, `prefetch.js` - offline client (see [Offline Support](offline.md))
