// OPD > Doctor Dashboard: the page script, moved out of Views/OPD/DoctorDashboard.cshtml (kept under the .NET
// string-literal limit, CS8103). The doctor-room map comes from the view as window.ddDoctorRoomMap.
        let currentSchedulesList = [];
        let activePatientId = null;
        let activeOPDServiceId = null;
        let autoRefreshInterval = null;
        let refreshCountdown = 30;
        
        // Global variables for queue and tabs
        let allQueuePatients = [];
        let activeQueueTab = 'active'; // 'active' or 'completed'
        
        // Use a Set to track which patients have been called in this session
        const calledPatientsSet = new Set();
        let callingPatientId = null;

        const doctorRoomMap = window.ddDoctorRoomMap || {};   // set by the view (DoctorDashboard.cshtml)

        function toggleDarkMode() {
            const container = document.getElementById('config-page-container');
            if (!container) return;
            
            const isDark = container.classList.toggle('dark-mode');
            document.body.classList.toggle('dark-mode', isDark);
            
            // Save preference
            localStorage.setItem('theme', isDark ? 'dark' : 'light');
            
            // Update button UI
            const icon = document.getElementById('darkModeIcon');
            const text = document.getElementById('darkModeText');
            if (isDark) {
                if (icon) icon.className = 'bi bi-sun-fill text-warning';
                if (text) text.innerText = 'Light Mode';
            } else {
                if (icon) icon.className = 'bi bi-moon-stars-fill';
                if (text) text.innerText = 'Dark Mode';
            }
        }

        // Dark Mode self-executing preference load
        (function() {
            const theme = localStorage.getItem('theme');
            if (theme === 'dark') {
                document.body.classList.add('dark-mode');
                document.addEventListener('DOMContentLoaded', () => {
                    const container = document.getElementById('config-page-container');
                    if (container) {
                        container.classList.add('dark-mode');
                        const icon = document.getElementById('darkModeIcon');
                        const text = document.getElementById('darkModeText');
                        if (icon) icon.className = 'bi bi-sun-fill text-warning';
                        if (text) text.innerText = 'Light Mode';
                    }
                });
            }
        })();

        // Auto Refresh Handlers
        function startAutoRefresh() {
            stopAutoRefresh();
            refreshCountdown = 30;
            updateCountdownLabel();
            
            autoRefreshInterval = setInterval(() => {
                refreshCountdown--;
                updateCountdownLabel();
                
                if (refreshCountdown <= 0) {
                    fetchQueue();
                    refreshCountdown = 30;
                }
            }, 1000);
        }

        // Search queue filter
        function filterQueueTable() {
            const q = document.getElementById('queueSearch').value.toLowerCase().trim();
            const rows = document.querySelectorAll('#queueTable tbody tr');
            rows.forEach(row => {
                // Ignore spinner loading rows
                if (row.cells.length === 1 && row.cells[0].colSpan === 5) return;
                
                const text = row.innerText.toLowerCase();
                if (text.includes(q)) {
                    row.style.display = '';
                } else {
                    row.style.display = 'none';
                }
            });
        }

        function stopAutoRefresh() {
            if (autoRefreshInterval) {
                clearInterval(autoRefreshInterval);
                autoRefreshInterval = null;
            }
            document.getElementById('lblCountdown').innerText = '';
        }

        function toggleAutoRefresh() {
            const chk = document.getElementById('chkAutoRefresh');
            if (chk.checked) {
                startAutoRefresh();
            } else {
                stopAutoRefresh();
            }
        }

        function updateCountdownLabel() {
            const lbl = document.getElementById('lblCountdown');
            if (lbl && autoRefreshInterval) {
                lbl.innerText = `(${refreshCountdown}s)`;
            }
        }

        function onDoctorChanged() {
            fetchQueue();
            updateRoomBadge();
        }

        function updateRoomBadge() {
            const select = document.getElementById('ddlDoctorDashboard');
            const container = document.getElementById('roomBadgeContainer');
            container.innerHTML = '';
            
            if (select && select.selectedOptions && select.selectedOptions[0]) {
                const docName = select.selectedOptions[0].text.split(' (')[0];
                const roomInfo = doctorRoomMap[docName];
                if (roomInfo) {
                    container.innerHTML = `
                        <span class="badge bg-purple border text-white px-3 py-2 rounded-pill fs-7 shadow-xs">
                            <i class="bi bi-geo-alt-fill me-1"></i>${roomInfo}
                        </span>`;
                }
            }
        }

        function changeQueueTab(tabName) {
            activeQueueTab = tabName;
            document.querySelectorAll('.segmented-tab').forEach(t => t.classList.remove('active'));
            if (tabName === 'active') {
                document.getElementById('tabActive').classList.add('active');
            } else {
                document.getElementById('tabCompleted').classList.add('active');
            }
            renderQueueTable();
        }

        async function fetchQueue() {
            const select = document.getElementById('ddlDoctorDashboard');
            if (!select || !select.value) {
                renderEmptyQueue("Please select a doctor to load the consulting queue.");
                return;
            }

            const doctorId = select.value;
            try {
                const res = await fetch(`/OPD/GetDoctorConsultingQueue?doctorId=${doctorId}`);
                const result = await res.json();
                
                if (result.isSuccess) {
                    document.getElementById('statWaiting').innerText = result.totalWaiting;
                    document.getElementById('statCompleted').innerText = result.totalCompleted;
                    
                    allQueuePatients = result.data || [];
                    renderQueueTable();

                    // Auto-select patient from URL if present
                    const urlParams = (window.emrQuery || new URLSearchParams(location.search));
                    const autoPatientId = urlParams.get('patientId');
                    if (autoPatientId && !window._autoSelected) {
                        window._autoSelected = true;
                        const patient = allQueuePatients.find(p => p.patientId == autoPatientId);
                        if (patient) {
                            const pyStatus = (patient.paymentStatus || 'U').toUpperCase();
                            const hasDue = pyStatus === 'U' || pyStatus === 'R';
                            startConsulting(patient.opdServiceId, patient.patientId, patient.patientName, patient.patientCode, patient.gender, patient.age, patient.tokenNo, hasDue);
                        }
                    }
                } else {
                    console.error("Error loading queue details.");
                }
            } catch (err) {
                console.error("Connection failed:", err);
            }
        }

        // ── Look helpers: initials avatar, today-at-a-glance cards, greeting ──
        const ddPalette = ['#4f46e5', '#059669', '#e11d48', '#d97706', '#0284c7', '#c026d3', '#0891b2', '#16a34a', '#7c3aed', '#475569'];
        function avatarColor(id) { return ddPalette[Math.abs(parseInt(id, 10) || 0) % ddPalette.length]; }
        function initialsOf(name) {
            const words = String(name || '').replace(/^(mr|mrs|ms|miss|dr|master|baby)\.?\s+/i, '').trim().split(/\s+/).filter(Boolean);
            return (words.slice(0, 2).map(w => w[0]).join('') || '?').toUpperCase();
        }
        function updateGlanceCards(list, completedCount) {
            const total = list.length;
            const set = (id, v) => { const el = document.getElementById(id); if (el) el.innerText = v; };
            set('statTotal', total);
            set('statSkipped', list.filter(x => x.status === 'Skipped').length);
            const video = list.filter(x => (x.consultingType || '').toLowerCase() === 'video').length;
            set('statVideo', video);
            set('statWalkIn', total - video);
            const pct = total ? Math.round(completedCount * 100 / total) : 0;
            set('statProgressPct', pct + '%');
            const bar = document.getElementById('statProgressBar');
            if (bar) bar.style.width = pct + '%';
        }
        function paintGreeting() {
            const h = new Date().getHours();
            const g = document.getElementById('ddGreeting');
            if (g) g.innerText = h < 12 ? 'Good morning' : h < 17 ? 'Good afternoon' : 'Good evening';
            const d = document.getElementById('ddToday');
            if (d) d.innerText = new Date().toLocaleDateString('en-GB', { weekday: 'long', day: '2-digit', month: 'short', year: 'numeric' });
        }

        function renderEmptyQueue(message) {
            const tbody = document.querySelector('#queueTable tbody');
            tbody.innerHTML = `
                <tr>
                    <td colspan="5" class="dd-queue-empty">
                        <i class="bi bi-inbox"></i>
                        <p class="mb-0">${message}</p>
                    </td>
                </tr>`;
        }

        function renderQueueTable() {
            const list = allQueuePatients;
            const doctorId = document.getElementById('ddlDoctorDashboard')?.value || 0;
            
            // Count active vs completed in the result set
            const activePatients = list.filter(item => item.status === 'Consulting' || item.status === 'Skipped');
            const completedPatients = list.filter(item => item.status === 'Completed');
            
            // Update tab count badges
            const badgeActive = document.getElementById('badgeActiveCount');
            const badgeCompleted = document.getElementById('badgeCompletedCount');
            if (badgeActive) badgeActive.innerText = activePatients.length;
            if (badgeCompleted) badgeCompleted.innerText = completedPatients.length;
            updateGlanceCards(list, completedPatients.length);
            
            const filteredList = activeQueueTab === 'active' ? activePatients : completedPatients;
            
            const tbody = document.querySelector('#queueTable tbody');
            tbody.innerHTML = '';
            
            if (filteredList.length === 0) {
                renderEmptyQueue(activeQueueTab === 'active' 
                    ? "No pending patients in consulting queue for this doctor today."
                    : "No completed consultations today yet.");
                
                if (activeOPDServiceId) {
                    const exists = list.some(x => x.opdServiceId === activeOPDServiceId);
                    if (!exists) {
                        clearActivePatient();
                    }
                }
                return;
            }

            filteredList.forEach(item => {
                const tr = document.createElement('tr');
                tr.id = `queueRow-${item.opdServiceId}`;
                if (item.opdServiceId === activeOPDServiceId) {
                    tr.classList.add('active-row');
                }
                
                let visitTime = '--:--';
                if (item.slotStartTime) {
                    const parts = item.slotStartTime.split(':');
                    let hr = parseInt(parts[0], 10);
                    let min = parseInt(parts[1], 10);
                    
                    const formatTime = (h, m) => {
                        const ampm = h >= 12 ? 'PM' : 'AM';
                        const h12 = h % 12 || 12;
                        return `${h12.toString().padStart(2, '0')}:${m.toString().padStart(2, '0')} ${ampm}`;
                    };
                    
                    const startStr = formatTime(hr, min);
                    
                    if (item.slotDurationMinutes) {
                        min += item.slotDurationMinutes;
                        hr += Math.floor(min / 60);
                        min = min % 60;
                        const endStr = formatTime(hr, min);
                        visitTime = `${startStr} - ${endStr}`;
                    } else {
                        visitTime = startStr;
                    }
                } else if (item.visitDate) {
                    visitTime = new Date(item.visitDate).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
                }
                    
                const pyStatus = (item.paymentStatus || 'U').toUpperCase();
                const hasDue = pyStatus === 'U' || pyStatus === 'R';
                const dueBadge = hasDue
                    ? `<span class="dd-pill dd-pill-warn"><i class="bi bi-exclamation-triangle-fill"></i>${pyStatus === 'R' ? 'PARTIAL DUE' : 'DUE'}</span>`
                    : `<span class="dd-pill dd-pill-ok"><i class="bi bi-check-circle-fill"></i>PAID</span>`;

                // Called patient indicator
                const isCalled = calledPatientsSet.has(item.opdServiceId);
                const isCurrentlyCalling = callingPatientId === item.opdServiceId;
                
                let callingAnim = '';
                if (isCurrentlyCalling) {
                    callingAnim = `
                        <div class="sound-wave">
                            <span></span><span></span><span></span><span></span>
                        </div>
                    `;
                }
                
                const statusBadge = item.status === 'Completed'
                    ? `<span class="dd-pill dd-pill-done"><i class="bi bi-check-circle-fill"></i>COMPLETED</span>`
                    : item.status === 'Skipped'
                        ? `<span class="dd-pill dd-pill-skip"><i class="bi bi-skip-forward-fill"></i>SKIPPED</span>`
                        : isCalled
                            ? `<span class="dd-pill dd-pill-called"><i class="bi bi-megaphone-fill"></i>CALLED ${callingAnim}</span>`
                            : item.isEmrDone
                                ? `<span class="dd-pill dd-pill-emr"><i class="bi bi-clipboard2-check-fill"></i>EMR DONE</span>`
                                : `<span class="dd-pill dd-pill-wait"><i class="bi bi-hourglass-split"></i>WAITING</span>`;

                // Action buttons based on status
                let actionButtons = '';
                if (item.status === 'Completed') {
                    actionButtons = `
                        <button class="dd-act-main dd-act-outline" onclick="startConsulting(${item.opdServiceId}, ${item.patientId}, '${item.patientName}', '${item.patientCode}', '${item.gender}', ${item.age}, '${item.tokenNo || ''}', ${hasDue})">
                            <i class="bi bi-eye"></i> Review record
                        </button>
                    `;
                } else {
                    const skipButton = item.status === 'Skipped' ? '' : `
                        <button data-permission="OPD.DOCTORDASHBOARD:TOKEN_STATUS" class="dd-act-btn dd-act-skip" title="Skip / pass patient" aria-label="Skip patient" onclick="skipConsulting(${item.opdServiceId})">
                            <i class="bi bi-skip-forward"></i>
                        </button>
                    `;
                    actionButtons = `
                        <button class="dd-act-main" onclick="startConsulting(${item.opdServiceId}, ${item.patientId}, '${item.patientName}', '${item.patientCode}', '${item.gender}', ${item.age}, '${item.tokenNo || ''}', ${hasDue})">
                            <i class="bi bi-journal-medical"></i> Start EMR
                        </button>
                        <button class="dd-act-btn dd-act-call" title="Call patient" aria-label="Call patient" onclick="callPatient(${item.opdServiceId}, '${item.patientName}', '${item.tokenNo}')">
                            <i class="bi bi-megaphone"></i>
                        </button>
                        ${skipButton}
                        <button data-permission="OPD.DOCTORDASHBOARD:TOKEN_STATUS" class="dd-act-btn dd-act-done" title="Mark consultation completed" aria-label="Mark completed" onclick="completeConsulting(${item.opdServiceId}, '${item.patientName}', ${item.isEmrDone})">
                            <i class="bi bi-check-lg"></i>
                        </button>
                    `;
                }

                if (item.isEmrDone) {
                    actionButtons += `
                        <button class="dd-act-btn dd-act-print" title="Print prescription" aria-label="Print prescription" onclick="window.open('/OPD/PrintPrescription?opdServiceId=${item.opdServiceId}&doctorId=${doctorId}', '_blank')">
                            <i class="bi bi-printer"></i>
                        </button>
                    `;
                }
                // OPD > Certificates (SQLScripts/2341): certificate from this visit (hidden without the DRAFT control)
                actionButtons += `
                    <button data-permission="OPD.CERTIFICATES:DRAFT" class="dd-act-btn dd-act-print" title="Issue certificate" aria-label="Issue certificate" onclick="window.open('/Certificates/Create?opdServiceId=${item.opdServiceId}', '_blank')">
                        <i class="bi bi-patch-check"></i>
                    </button>
                `;

                // ── Video / Walk-In badge ────────────────────────────────────
                const isVideo = (item.consultingType || '').toLowerCase() === 'video';
                const consultTypeBadge = isVideo
                    ? `<span class="dd-pill dd-pill-video" title="Video consultation"><i class="bi bi-camera-video-fill"></i>Video</span>`
                    : `<span class="dd-pill dd-pill-walkin" title="Walk-in consultation"><i class="bi bi-person-walking"></i>Walk-in</span>`;

                // ── Join Video button (only for fully-paid video patients with a link) ──
                let videoBtn = '';
                if (isVideo && item.videoHostUrl) {
                    videoBtn = `<a href="${item.videoHostUrl}" target="_blank" class="dd-act-btn dd-act-video" title="Join video consultation as host" aria-label="Join video consultation">
                        <i class="bi bi-camera-video-fill"></i>
                    </a>`;
                }

                tr.innerHTML = `
                    <td class="ps-3"><span class="dd-token">${item.tokenNo || 'N/A'}</span></td>
                    <td>
                        <div class="dd-pt">
                            <div class="dd-pt-avatar" style="background:${avatarColor(item.patientId)}">${initialsOf(item.patientName)}</div>
                            <div class="min-w-0">
                                <div class="dd-pt-name">${item.patientName}</div>
                                <div class="dd-pt-meta">
                                    ${consultTypeBadge}
                                    <span>${item.patientCode} · ${item.gender || '-'}, ${item.age || '-'} yrs</span>
                                </div>
                            </div>
                        </div>
                    </td>
                    <td><span class="dd-time"><i class="bi bi-clock"></i>${visitTime}</span></td>
                    <td>
                        <div class="d-flex flex-column gap-1 align-items-start">
                            ${dueBadge}
                            ${statusBadge}
                        </div>
                    </td>
                    <td class="text-end pe-3">
                        <div class="dd-act">
                            ${videoBtn}
                            ${actionButtons}
                        </div>
                    </td>
                `;
                tbody.appendChild(tr);
            });

            filterQueueTable();
        }

        function startConsulting(opdServiceId, patientId, name, code, gender, age, tokenNo, hasDue) {
            document.querySelectorAll('#queueTable tbody tr').forEach(tr => tr.classList.remove('active-row'));
            const row = document.getElementById(`queueRow-${opdServiceId}`);
            if (row) row.classList.add('active-row');

            activePatientId = patientId;
            activeOPDServiceId = opdServiceId;

            // Find current status from global array
            const patientObj = allQueuePatients.find(x => x.opdServiceId === opdServiceId);
            const isCompleted = patientObj && patientObj.status === 'Completed';

            // Update top status card
            document.getElementById('statActivePatient').innerText = `${tokenNo} - ${name}`;
            const activeNote = document.getElementById('statActiveNote');
            if (activeNote) activeNote.innerText = isCompleted ? 'Reviewing a completed consultation' : 'Consultation open';

            // Load patient info panel
            const photoUrl = patientObj ? patientObj.photoPath : null;
            const avatarHtml = photoUrl
                ? `<img src="${photoUrl}" alt="${name}" />`
                : `<div class="dd-pp-initials">${initialsOf(name)}</div>`;

            const panel = document.getElementById('patientDetailCard');
            panel.innerHTML = `
                <div class="dd-pp-head">
                    <div class="dd-pp-top">
                        <span><i class="bi bi-person-vcard me-1"></i>${isCompleted ? 'Consultation record' : 'Active patient'}</span>
                        <span class="dd-pp-token">Token ${tokenNo}</span>
                    </div>
                    <div class="dd-pp-who">
                        ${avatarHtml}
                        <div class="text-start min-w-0">
                            <div class="dd-pp-name text-truncate">${name}</div>
                            <div class="dd-pp-meta">${code} · ${gender || '-'}, ${age || '-'} yrs</div>
                        </div>
                    </div>
                </div>
                <div class="card-body p-3">

                    ${hasDue ? `
                    <div class="alert alert-warning py-1.5 px-2.5 small mb-2.5 d-flex align-items-center">
                        <i class="bi bi-exclamation-triangle-fill text-warning fs-6 me-2"></i>
                        <span style="font-size: 0.72rem; line-height: 1.3;"><strong>Attention:</strong> Outstanding payment dues.</span>
                    </div>` : ''}

                    <h6 class="dd-pp-section">
                        <span><i class="bi bi-activity text-primary me-1"></i>Latest vitals</span>
                        <span id="vitalRecordedOn" class="badge bg-light text-secondary border fw-normal" style="font-size: 0.7rem;">Loading...</span>
                    </h6>
                    <div class="row g-2 text-center mb-2.5" id="vitalsGrid">
                        <!-- BP -->
                        <div class="col-6">
                            <div class="vital-box p-1.5 border rounded shadow-xs" id="boxBP">
                                <small class="text-muted d-block" style="font-size:0.72rem;"><i class="bi bi-heart-fill text-danger me-1"></i>BP (SYS/DIA)</small>
                                <span class="fw-bold text-dark fs-6" id="vitalBP">--/--</span>
                                <small class="text-muted d-block" style="font-size:0.6rem; margin-top: -2px;">mmHg</small>
                            </div>
                        </div>
                        <!-- Pulse -->
                        <div class="col-6">
                            <div class="vital-box p-1.5 border rounded shadow-xs" id="boxPulse">
                                <small class="text-muted d-block" style="font-size:0.72rem;"><i class="bi bi-activity text-danger me-1"></i>Pulse Rate</small>
                                <span class="fw-bold text-dark fs-6" id="vitalPulse">--</span>
                                <small class="text-muted d-block" style="font-size:0.6rem; margin-top: -2px;">bpm</small>
                            </div>
                        </div>
                        <!-- Temp -->
                        <div class="col-6">
                            <div class="vital-box p-1.5 border rounded shadow-xs" id="boxTemp">
                                <small class="text-muted d-block" style="font-size:0.72rem;"><i class="bi bi-thermometer-half text-warning me-1"></i>Temperature</small>
                                <span class="fw-bold text-dark fs-6" id="vitalTemp">--</span>
                                <small class="text-muted d-block" style="font-size:0.6rem; margin-top: -2px;">&deg;F</small>
                            </div>
                        </div>
                        <!-- SpO2 -->
                        <div class="col-6">
                            <div class="vital-box p-1.5 border rounded shadow-xs" id="boxSpO2">
                                <small class="text-muted d-block" style="font-size:0.72rem;"><i class="bi bi-droplet-fill text-info me-1"></i>SpO&#8322;</small>
                                <span class="fw-bold text-dark fs-6" id="vitalSpO2">--</span>
                                <small class="text-muted d-block" style="font-size:0.6rem; margin-top: -2px;">%</small>
                            </div>
                        </div>
                        <!-- Weight -->
                        <div class="col-6">
                            <div class="vital-box p-1.5 border rounded shadow-xs" id="boxWeight">
                                <small class="text-muted d-block" style="font-size:0.72rem;"><i class="bi bi-speedometer2 text-success me-1"></i>Weight</small>
                                <span class="fw-bold text-dark fs-6" id="vitalWeight">--</span>
                                <small class="text-muted d-block" style="font-size:0.6rem; margin-top: -2px;">kg</small>
                            </div>
                        </div>
                        <!-- Blood Glucose -->
                        <div class="col-6">
                            <div class="vital-box p-1.5 border rounded shadow-xs" id="boxGlucose">
                                <small class="text-muted d-block" style="font-size:0.72rem;"><i class="bi bi-droplet-half text-primary me-1"></i>Glucose</small>
                                <span class="fw-bold text-dark fs-6" id="vitalGlucose">--</span>
                                <small class="text-muted d-block" style="font-size:0.6rem; margin-top: -2px;" id="vitalGlucoseType">mg/dL</small>
                            </div>
                        </div>
                        <!-- RR & Pain (hidden by default unless they exist) -->
                        <div class="col-6" id="boxRRCol" style="display:none;">
                            <div class="vital-box p-1.5 border rounded shadow-xs" id="boxRR">
                                <small class="text-muted d-block" style="font-size:0.72rem;"><i class="bi bi-lungs-fill text-info me-1"></i>Resp Rate</small>
                                <span class="fw-bold text-dark fs-6" id="vitalRR">--</span>
                                <small class="text-muted d-block" style="font-size:0.6rem; margin-top: -2px;">rpm</small>
                            </div>
                        </div>
                        <div class="col-6" id="boxPainCol" style="display:none;">
                            <div class="vital-box p-1.5 border rounded shadow-xs" id="boxPain">
                                <small class="text-muted d-block" style="font-size:0.72rem;"><i class="bi bi-emoji-expressionless-fill text-warning me-1"></i>Pain Score</small>
                                <span class="fw-bold text-dark fs-6" id="vitalPain">--</span>
                                <small class="text-muted d-block" style="font-size:0.6rem; margin-top: -2px;">/10</small>
                            </div>
                        </div>
                    </div>

                    <div class="d-flex gap-2 justify-content-between border-top pt-2.5 mb-2.5">
                        <a href="/Vitals/History?patientId=${patientId}" target="_blank" class="btn btn-sm btn-outline-info flex-fill fw-semibold py-1" style="font-size: 0.76rem;">
                            <i class="bi bi-clock-history me-1"></i> History
                        </a>
                        <a data-permission="OPD.DOCTORDASHBOARD:RECORD_VITALS" href="/Vitals/RecordVital?patientId=${patientId}&opdServiceId=${opdServiceId}&returnUrl=%2FOPD%2FDoctorDashboard%3FpatientId%3D${patientId}" class="btn btn-sm btn-outline-primary flex-fill fw-semibold py-1" style="font-size: 0.76rem;">
                            <i class="bi bi-plus-circle me-1"></i> Add Vitals
                        </a>
                    </div>

                    <button class="btn btn-primary w-100 mt-1 dd-pp-open" onclick="triggerEMRStub()">
                        <i class="bi bi-journal-medical me-1"></i>Open EMR consultation record
                    </button>
                </div>
            `;

            fetchPatientVitals(patientId);
        }

        function setBoxStatus(boxId, status) {
            const el = document.getElementById(boxId);
            if (!el) return;
            el.classList.remove('normal', 'warning', 'critical');
            
            if (status === 'ok') {
                el.classList.add('normal');
            } else if (status === 'warn') {
                el.classList.add('warning');
            } else if (status === 'high') {
                el.classList.add('critical');
            }
        }

        async function fetchPatientVitals(patientId) {
            try {
                const res = await fetch(`/Vitals/GetLatest?patientId=${patientId}`);
                const data = await res.json();
                
                const bpEl = document.getElementById('vitalBP');
                const pulseEl = document.getElementById('vitalPulse');
                const tempEl = document.getElementById('vitalTemp');
                const weightEl = document.getElementById('vitalWeight');
                const spo2El = document.getElementById('vitalSpO2');
                const glucoseEl = document.getElementById('vitalGlucose');
                const glucoseTypeEl = document.getElementById('vitalGlucoseType');
                const rrEl = document.getElementById('vitalRR');
                const painEl = document.getElementById('vitalPain');
                
                const dateEl = document.getElementById('vitalRecordedOn');
                
                if (data && data.found) {
                    if (bpEl) bpEl.innerText = `${data.bpSystolic || '--'}/${data.bpDiastolic || '--'}`;
                    if (pulseEl) pulseEl.innerText = data.pulseRate ? `${data.pulseRate}` : '--';
                    if (tempEl) tempEl.innerText = data.temperature ? `${data.temperature}` : '--';
                    if (weightEl) weightEl.innerText = data.weight ? `${data.weight}` : '--';
                    if (spo2El) spo2El.innerText = data.spO2 ? `${data.spO2}` : '--';
                    if (glucoseEl) glucoseEl.innerText = data.bloodGlucose ? `${data.bloodGlucose}` : '--';
                    if (glucoseTypeEl && data.bloodGlucose) glucoseTypeEl.innerText = `mg/dL (${data.glucoseType || 'Random'})`;

                    // Dynamic classification & alert coloring
                    if (data.bpSystolic && data.bpDiastolic) {
                        const sys = data.bpSystolic;
                        const dia = data.bpDiastolic;
                        const okBP = sys >= 90 && sys <= 120 && dia >= 60 && dia <= 80;
                        const warnBP = !okBP && sys < 140 && dia < 90;
                        setBoxStatus('boxBP', okBP ? 'ok' : warnBP ? 'warn' : 'high');
                    }
                    if (data.pulseRate) {
                        const p = data.pulseRate;
                        const s = p >= 60 && p <= 100 ? 'ok' : p < 50 || p > 120 ? 'high' : 'warn';
                        setBoxStatus('boxPulse', s);
                    }
                    if (data.temperature) {
                        const t = data.temperature;
                        const s = t >= 97 && t <= 99 ? 'ok' : t < 95 || t > 101 ? 'high' : 'warn';
                        setBoxStatus('boxTemp', s);
                    }
                    if (data.spO2) {
                        const s = data.spO2;
                        const status = s >= 95 ? 'ok' : s < 90 ? 'high' : 'warn';
                        setBoxStatus('boxSpO2', status);
                    }
                    if (data.bloodGlucose) {
                        const g = data.bloodGlucose;
                        const s = g >= 70 && g <= 140 ? 'ok' : g > 300 ? 'high' : 'warn';
                        setBoxStatus('boxGlucose', s);
                    }

                    // Optional fields
                    if (data.respiratoryRate) {
                        if (rrEl) rrEl.innerText = `${data.respiratoryRate}`;
                        const r = data.respiratoryRate;
                        const s = r >= 12 && r <= 20 ? 'ok' : r < 8 || r > 30 ? 'high' : 'warn';
                        setBoxStatus('boxRR', s);
                        document.getElementById('boxRRCol').style.display = '';
                    } else {
                        document.getElementById('boxRRCol').style.display = 'none';
                    }

                    if (data.painScore !== null && data.painScore !== undefined) {
                        if (painEl) painEl.innerText = `${data.painScore}`;
                        const ps = data.painScore;
                        const s = ps <= 3 ? 'ok' : ps <= 6 ? 'warn' : 'high';
                        setBoxStatus('boxPain', s);
                        document.getElementById('boxPainCol').style.display = '';
                    } else {
                        document.getElementById('boxPainCol').style.display = 'none';
                    }

                    if (dateEl) dateEl.innerText = `Recorded: ${data.recordedOn || 'N/A'}`;
                } else {
                    // Set all to default blank
                    if (bpEl) bpEl.innerText = '--/--';
                    if (pulseEl) pulseEl.innerText = '--';
                    if (tempEl) tempEl.innerText = '--';
                    if (weightEl) weightEl.innerText = '--';
                    if (spo2El) spo2El.innerText = '--';
                    if (glucoseEl) glucoseEl.innerText = '--';
                    document.getElementById('boxRRCol').style.display = 'none';
                    document.getElementById('boxPainCol').style.display = 'none';
                    
                    setBoxStatus('boxBP', '');
                    setBoxStatus('boxPulse', '');
                    setBoxStatus('boxTemp', '');
                    setBoxStatus('boxSpO2', '');
                    setBoxStatus('boxWeight', '');
                    setBoxStatus('boxGlucose', '');

                    if (dateEl) dateEl.innerText = 'No records';
                }
            } catch (err) {
                console.error("Vitals load failed:", err);
                const dateEl = document.getElementById('vitalRecordedOn');
                if (dateEl) dateEl.innerText = 'Error loading';
            }
        }

        function clearActivePatient() {
            activePatientId = null;
            activeOPDServiceId = null;
            document.getElementById('statActivePatient').innerText = 'None';
            const activeNote = document.getElementById('statActiveNote');
            if (activeNote) activeNote.innerHTML = 'Click <b>Start EMR</b> on a patient to begin';
            
            const panel = document.getElementById('patientDetailCard');
            panel.innerHTML = `
                <div class="dd-empty">
                    <div class="dd-empty-icon"><i class="bi bi-person-vcard"></i></div>
                    <h3>No patient active</h3>
                    <p>Select a patient in the queue and click <strong>Start EMR</strong> to see their profile and latest vitals.</p>
                </div>`;
        }

        function getVoiceForGender(gender) {
            const voices = window.speechSynthesis.getVoices();
            if (!voices || voices.length === 0) return null;

            const g = (gender || 'Male').toLowerCase();
            const enVoices = voices.filter(v => v.lang.startsWith('en-') || v.lang.startsWith('en_'));
            const candidateVoices = enVoices.length > 0 ? enVoices : voices;

            if (g === 'female') {
                const femaleKeywords = ['female', 'zira', 'samantha', 'karen', 'hazel', 'susan', 'victoria', 'google us english', 'fiona', 'tessa', 'moira', 'veena'];
                for (const kw of femaleKeywords) {
                    const match = candidateVoices.find(v => v.name.toLowerCase().includes(kw));
                    if (match) return match;
                }
                return candidateVoices[0];
            } else {
                const maleKeywords = ['male', 'david', 'alex', 'daniel', 'george', 'ravi', 'microsoft david', 'mark'];
                for (const kw of maleKeywords) {
                    const match = candidateVoices.find(v => {
                        const nameLower = v.name.toLowerCase();
                        return nameLower.includes(kw) && (kw !== 'male' || !nameLower.includes('female'));
                    });
                    if (match) return match;
                }
                return candidateVoices[0];
            }
        }

        // Pre-trigger voice loading
        if ('speechSynthesis' in window) {
            window.speechSynthesis.getVoices();
        }

        function callPatient(opdServiceId, name, tokenNo) {
            calledPatientsSet.add(opdServiceId);
            callingPatientId = opdServiceId;
            
            // Re-render table to display sound wave animation
            renderQueueTable();
            
            // Speech synthesis call out for premium standard doctor dashboard experience!
            if ('speechSynthesis' in window) {
                // Cancel any pending speech
                window.speechSynthesis.cancel();
                
                // Set dynamic voice and room name based on selected doctor
                const doctorSelect = document.getElementById('ddlDoctorDashboard');
                const selectedOpt = doctorSelect ? doctorSelect.selectedOptions[0] : null;
                
                let text = `Token number ${tokenNo}, patient ${name}, please come to `;
                if (selectedOpt) {
                    const docName = selectedOpt.text.split(' (')[0];
                    const roomInfo = doctorRoomMap[docName];
                    if (roomInfo) {
                        text += `Consulting room ${roomInfo}`;
                    } else {
                        text += "consulting room";
                    }
                } else {
                    text += "consulting room";
                }
                
                const utterance = new SpeechSynthesisUtterance(text);
                utterance.rate = 0.9;

                const docGender = selectedOpt ? (selectedOpt.getAttribute('data-gender') || 'Male') : 'Male';
                const voice = getVoiceForGender(docGender);
                if (voice) {
                    utterance.voice = voice;
                }
                
                utterance.onend = function() {
                    callingPatientId = null;
                    renderQueueTable();
                };
                utterance.onerror = function() {
                    callingPatientId = null;
                    renderQueueTable();
                };
                
                window.speechSynthesis.speak(utterance);
            } else {
                setTimeout(() => {
                    callingPatientId = null;
                    renderQueueTable();
                }, 2000);
            }

            Swal.fire({
                toast: true,
                position: 'top-end',
                icon: 'success',
                title: `Called Token ${tokenNo}: ${name}`,
                showConfirmButton: false,
                timer: 2000
            });
        }

        function completeConsultingFromNotes() {
            if (!activeOPDServiceId) return;
            const patient = allQueuePatients.find(p => p.opdServiceId === activeOPDServiceId);
            if (patient) {
                completeConsulting(activeOPDServiceId, patient.patientName, patient.isEmrDone);
            } else {
                completeConsulting(activeOPDServiceId);
            }
        }

        async function completeConsulting(id, patientName = null, isEmrDone = true) {
            let title = 'Complete Consultation?';
            let text = "Are you sure you want to mark this patient's consultation as completed?";
            let icon = 'question';

            if (isEmrDone === false) {
                title = 'Warning: EMR Not Done';
                text = `EMR is not done for patient ${patientName}. Still you want to complete?`;
                icon = 'warning';
            }

            Swal.fire({
                title: title,
                text: text,
                icon: icon,
                showCancelButton: true,
                confirmButtonColor: '#10b981',
                cancelButtonColor: '#3085d6',
                confirmButtonText: 'Yes, complete!'
            }).then(async (result) => {
                if (result.isConfirmed) {
                    try {
                        const res = await fetch('/OPD/UpdateTokenStatus', {
                            method: 'POST',
                            headers: { 'Content-Type': 'application/json' },
                            body: JSON.stringify({ id: id, status: 'Completed' })
                        });
                        
                        const json = await res.json();
                        if (json.isSuccess) {
                            Swal.fire({
                                toast: true,
                                position: 'top-end',
                                icon: 'success',
                                title: 'Consultation marked completed',
                                showConfirmButton: false,
                                timer: 1500
                            });
                            
                            // Remove from called patients tracking and local storage drafts on complete
                            calledPatientsSet.delete(id);
                            localStorage.removeItem('emr_notes_opd_' + id);
                            
                            if (id === activeOPDServiceId) {
                                clearActivePatient();
                            }

                            fetchQueue();
                        } else {
                            Swal.fire('Error', json.message, 'error');
                        }
                    } catch (err) {
                        console.error(err);
                        Swal.fire('Error', 'An unexpected error occurred.', 'error');
                    }
                }
            });
        }

        async function skipConsulting(id) {
            Swal.fire({
                title: 'Skip/Pass Patient?',
                text: "Are you sure you want to skip this patient? They will remain in the active queue but move to the bottom.",
                icon: 'warning',
                showCancelButton: true,
                confirmButtonColor: '#ef4444',
                cancelButtonColor: '#3085d6',
                confirmButtonText: 'Yes, skip!'
            }).then(async (result) => {
                if (result.isConfirmed) {
                    try {
                        const res = await fetch('/OPD/UpdateTokenStatus', {
                            method: 'POST',
                            headers: { 'Content-Type': 'application/json' },
                            body: JSON.stringify({ id: id, status: 'Skipped' })
                        });
                        
                        const json = await res.json();
                        if (json.isSuccess) {
                            Swal.fire({
                                toast: true,
                                position: 'top-end',
                                icon: 'success',
                                title: 'Patient marked as skipped',
                                showConfirmButton: false,
                                timer: 1500
                            });
                            
                            if (id === activeOPDServiceId) {
                                clearActivePatient();
                            }

                            fetchQueue();
                        } else {
                            Swal.fire('Error', json.message, 'error');
                        }
                    } catch (err) {
                        console.error(err);
                        Swal.fire('Error', 'An unexpected error occurred.', 'error');
                    }
                }
            });
        }

        // Auto-save and Load EMR Notes local storage functions
        function autoSaveNotes() {
            if (!activeOPDServiceId) return;
            const notes = {
                complaints: document.getElementById('emrComplaints')?.value || '',
                diagnosis: document.getElementById('emrDiagnosis')?.value || '',
                prescription: document.getElementById('emrPrescription')?.value || ''
            };
            localStorage.setItem('emr_notes_opd_' + activeOPDServiceId, JSON.stringify(notes));
        }

        function loadSavedNotes(opdServiceId) {
            const raw = localStorage.getItem('emr_notes_opd_' + opdServiceId);
            const notes = raw ? JSON.parse(raw) : { complaints: '', diagnosis: '', prescription: '' };
            
            const complaintsEl = document.getElementById('emrComplaints');
            const diagnosisEl = document.getElementById('emrDiagnosis');
            const prescriptionEl = document.getElementById('emrPrescription');
            
            if (complaintsEl) complaintsEl.value = notes.complaints || '';
            if (diagnosisEl) diagnosisEl.value = notes.diagnosis || '';
            if (prescriptionEl) prescriptionEl.value = notes.prescription || '';
        }

        function printPrescription() {
            if (!activePatientId || !activeOPDServiceId) {
                Swal.fire('Warning', 'No active patient selected.', 'warning');
                return;
            }
            
            const name = document.querySelector('#patientDetailCard h5.fw-bold')?.innerText || 'Patient';
            const idCode = document.querySelector('#patientDetailCard p.font-monospace')?.innerText || '';
            const metadata = document.querySelector('#patientDetailCard span.badge.bg-light.text-secondary')?.innerText || '';
            const tokenNo = document.querySelector('#patientDetailCard span.badge.bg-light.text-dark')?.innerText?.replace('Token: ', '') || '';
            
            // Gather vitals values
            const bp = document.getElementById('vitalBP')?.innerText || '--/--';
            const pulse = document.getElementById('vitalPulse')?.innerText || '--';
            const temp = document.getElementById('vitalTemp')?.innerText || '--';
            const spo2 = document.getElementById('vitalSpO2')?.innerText || '--';
            const weight = document.getElementById('vitalWeight')?.innerText || '--';
            const glucose = document.getElementById('vitalGlucose')?.innerText || '--';
            const glucoseType = document.getElementById('vitalGlucoseType')?.innerText || '';
            const recordedOn = document.getElementById('vitalRecordedOn')?.innerText || '';
            
            // Gather notes
            const complaints = document.getElementById('emrComplaints')?.value || '(None)';
            const diagnosis = document.getElementById('emrDiagnosis')?.value || '(None)';
            const prescription = document.getElementById('emrPrescription')?.value || '(None)';
            
            const doctorSelect = document.getElementById('ddlDoctorDashboard');
            const doctorName = doctorSelect?.selectedOptions[0]?.text?.split(' (')[0] || 'Consulting Doctor';
            
            const printWindow = window.open('', '_blank', 'width=800,height=900');
            const dateStr = new Date().toLocaleString();
            
            const htmlContent = `
                <!DOCTYPE html>
                <` + `html>
                <` + `head>
                    <title>Prescription - ${name}</title>
                    <link rel="stylesheet" href="~/css/fonts.css" />
                    <style>
                        body {
                            font-family: 'Inter', sans-serif;
                            color: #1e293b;
                            margin: 40px;
                            line-height: 1.5;
                        }
                        .header {
                            display: flex;
                            justify-content: space-between;
                            align-items: center;
                            border-bottom: 2px solid #6366f1;
                            padding-bottom: 20px;
                            margin-bottom: 30px;
                        }
                        .clinic-logo {
                            font-size: 24px;
                            font-weight: 800;
                            color: #6366f1;
                        }
                        .clinic-info {
                            text-align: right;
                            font-size: 13px;
                            color: #64748b;
                        }
                        .rx-title {
                            font-size: 28px;
                            font-weight: 700;
                            color: #1e293b;
                            letter-spacing: -0.5px;
                            margin-top: 0;
                        }
                        .patient-meta-grid {
                            display: grid;
                            grid-template-columns: 1fr 1fr;
                            gap: 15px;
                            background: #f8fafc;
                            padding: 20px;
                            border-radius: 12px;
                            border: 1px solid #e2e8f0;
                            margin-bottom: 30px;
                            font-size: 14px;
                        }
                        .meta-item strong {
                            color: #475569;
                        }
                        .section-title {
                            font-size: 15px;
                            font-weight: 700;
                            text-transform: uppercase;
                            color: #4f46e5;
                            border-bottom: 1px solid #e2e8f0;
                            padding-bottom: 6px;
                            margin-top: 25px;
                            margin-bottom: 12px;
                            letter-spacing: 0.5px;
                        }
                        .vitals-summary {
                            display: grid;
                            grid-template-columns: repeat(3, 1fr);
                            gap: 12px;
                            margin-bottom: 25px;
                        }
                        .vital-card {
                            background: #ffffff;
                            border: 1px solid #e2e8f0;
                            padding: 10px 14px;
                            border-radius: 8px;
                            font-size: 13px;
                        }
                        .vital-card strong {
                            display: block;
                            color: #64748b;
                            font-size: 11px;
                            margin-bottom: 2px;
                        }
                        .notes-block {
                            white-space: pre-wrap;
                            background: #ffffff;
                            padding: 5px 0;
                            font-size: 14px;
                        }
                        .prescription-block {
                            font-size: 15px;
                            font-weight: 500;
                            color: #0f172a;
                            white-space: pre-wrap;
                            background: #f8fafc;
                            padding: 15px;
                            border-radius: 8px;
                            border-left: 4px solid #6366f1;
                        }
                        .footer {
                            margin-top: 60px;
                            border-top: 1px solid #e2e8f0;
                            padding-top: 20px;
                            display: flex;
                            justify-content: space-between;
                            font-size: 12px;
                            color: #94a3b8;
                        }
                        .signature-line {
                            text-align: right;
                            margin-top: 40px;
                        }
                        .signature-box {
                            display: inline-block;
                            width: 180px;
                            border-top: 1px solid #94a3b8;
                            text-align: center;
                            padding-top: 5px;
                            font-size: 13px;
                            font-weight: 500;
                            color: #475569;
                        }
                        @media print {
                            body { margin: 20px; }
                            .no-print { display: none; }
                        }
                    </style>
                </` + `head>
                <` + `body>
                    <div class="header">
                        <div>
                            <div class="clinic-logo">eClinicPlus+</div>
                            <div style="font-size: 12px; color: #64748b;">Healthcare Simplified</div>
                        </div>
                        <div class="clinic-info">
                            <strong>Date:</strong> ${dateStr}<br/>
                            <strong>OPD Visit ID:</strong> #${activeOPDServiceId}
                        </div>
                    </div>
                    
                    <h2 class="rx-title">PRESCRIPTION</h2>
                    
                    <div class="patient-meta-grid">
                        <div class="meta-item"><strong>Patient Name:</strong> ${name}</div>
                        <div class="meta-item"><strong>Token No:</strong> ${tokenNo}</div>
                        <div class="meta-item"><strong>Patient Code:</strong> ${idCode}</div>
                        <div class="meta-item"><strong>Details:</strong> ${metadata}</div>
                        <div class="meta-item"><strong>Consulting Doctor:</strong> ${doctorName}</div>
                    </div>
                    
                    <div class="section-title">Recorded Vitals (${recordedOn})</div>
                    <div class="vitals-summary">
                        <div class="vital-card"><strong>Blood Pressure</strong>${bp} mmHg</div>
                        <div class="vital-card"><strong>Pulse Rate</strong>${pulse} bpm</div>
                        <div class="vital-card"><strong>Temperature</strong>${temp} &deg;F</div>
                        <div class="vital-card"><strong>SpO2</strong>${spo2} %</div>
                        <div class="vital-card"><strong>Weight</strong>${weight} kg</div>
                        <div class="vital-card"><strong>Blood Glucose</strong>${glucose} ${glucoseType}</div>
                    </div>
                    
                    <div class="section-title">Chief Complaints</div>
                    <div class="notes-block">${complaints}</div>
                    
                    <div class="section-title">Diagnosis / Assessment</div>
                    <div class="notes-block">${diagnosis}</div>
                    
                    <div class="section-title">Rx (Prescriptions & Instructions)</div>
                    <div class="prescription-block">${prescription}</div>
                    
                    <div class="signature-line">
                        <br/><br/><br/>
                        <div class="signature-box">
                            Dr. ${doctorName}<br/>
                            <span style="font-size: 11px; font-weight: normal; color: #94a3b8;">Authorized Signature</span>
                        </div>
                    </div>
                    
                    <div class="footer">
                        <div>Generated via eClinicPlus+ Doctor Console</div>
                        <div>Page 1 of 1</div>
                    </div>
                    
                    <` + `script>
                        window.onload = function() {
                            window.print();
                        };
                    </` + `script>
                </` + `body>
                </` + `html>
            `;
            printWindow.document.write(htmlContent);
            printWindow.document.close();
        }

        // Dynamic EMR Patient Consultation Implementation
        async function triggerEMRStub() {
            if (!activeOPDServiceId) {
                Swal.fire({
                    icon: 'warning',
                    title: 'No Active Patient',
                    text: 'Please select a patient from the queue and click Start EMR first.'
                });
                return;
            }

            const doctorSelect = document.getElementById('ddlDoctorDashboard');
            if (!doctorSelect || !doctorSelect.value) {
                Swal.fire({
                    icon: 'warning',
                    title: 'No Doctor Selected',
                    text: 'Please select a consulting doctor first.'
                });
                return;
            }

            const doctorId = doctorSelect.value;
            Swal.fire({
                title: 'Loading EMR Template...',
                allowOutsideClick: false,
                didOpen: () => {
                    Swal.showLoading();
                }
            });

            try {
                const res = await fetch(`/OPD/GetPatientConsultationData?opdServiceId=${activeOPDServiceId}&doctorId=${doctorId}`);
                const data = await res.json();
                Swal.close();

                if (!data.success) {
                    Swal.fire({
                        icon: 'warning',
                        title: 'EMR Template Error',
                        text: data.message
                    });
                    return;
                }

                // Populate patient metadata
                $('#emrPatientId').val(data.booking.patientId);
                $('#emrDoctorId').val(doctorId);
                $('#emrTemplateId').val(data.template.templateId);
                $('#emrOPDServiceId').val(activeOPDServiceId);

                $('#emrOPDBillNo').val(data.booking.opdBillNo || 'N/A');
                $('#emrPatientCode').val(data.booking.patientCode || 'N/A');
                $('#emrPatientName').val(data.booking.patientName || 'N/A');
                $('#emrGender').val(data.booking.gender || 'N/A');
                $('#emrAge').val(data.booking.age ? (data.booking.age.includes('Year') ? data.booking.age : `${data.booking.age} Yrs`) : 'N/A');
                $('#emrMobileNumber').val(data.booking.mobileNumber || 'N/A');
                $('#emrVisitDate').val(data.booking.visitDate || 'N/A');
                
                // which template (SQLScripts/2483): the consultation's own once saved, else the doctor's own, else the speciality default
                const tplSrc = { SAVED: 'as saved with this consultation', DOCTOR: "doctor's own template", SPECIALITY: 'speciality template' }[data.template.source] || 'speciality template';
                $('#emrTemplateNameSub').text(data.template.templateName + ' · ' + tplSrc);

                // Set saved visit header info if available
                if (data.savedConsultation) {
                    $('#emrVisitType').val(data.savedConsultation.visitType);
                    $('#emrConsultationType').val(data.savedConsultation.consultationType);
                } else {
                    $('#emrVisitType').val('New');
                    $('#emrConsultationType').val(data.booking.bookedConsultingType || 'Walking');
                }
                // Refer To Doctor / Follow-Up Date (saved values, if any)
                await emrReferLoad(doctorId, data.savedConsultation);

                // Populate vitals reference bar
                const bp = $('#vitalBP').text() || '--/--';
                const pulse = $('#vitalPulse').text() || '--';
                const temp = $('#vitalTemp').text() || '--';
                const spo2 = $('#vitalSpO2').text() || '--';
                const weight = $('#vitalWeight').text() || '--';
                const glucose = $('#vitalGlucose').text() || '--';

                $('#emrVitalsReference').html(`
                    <span class="badge bg-danger-subtle text-danger border border-danger-subtle"><i class="bi bi-heart-fill me-1"></i>BP: ${bp} mmHg</span>
                    <span class="badge bg-primary-subtle text-primary border border-primary-subtle"><i class="bi bi-activity me-1"></i>Pulse: ${pulse} bpm</span>
                    <span class="badge bg-warning-subtle text-warning-emphasis border border-warning-subtle"><i class="bi bi-thermometer-half me-1"></i>Temp: ${temp} °F</span>
                    <span class="badge bg-info-subtle text-info-emphasis border border-info-subtle"><i class="bi bi-droplet-fill me-1"></i>SpO2: ${spo2}%</span>
                    <span class="badge bg-success-subtle text-success-emphasis border border-success-subtle"><i class="bi bi-speedometer2 me-1"></i>Weight: ${weight} kg</span>
                    <span class="badge bg-secondary-subtle text-secondary-emphasis border border-secondary-subtle"><i class="bi bi-droplet me-1"></i>Glucose: ${glucose}</span>
                `);

                // Parse any saved dynamic values
                let savedValues = {};
                if (data.savedConsultation && data.savedConsultation.emrDataJson) {
                    try {
                        savedValues = JSON.parse(data.savedConsultation.emrDataJson);
                    } catch (e) {
                        console.error('Failed to parse saved EMR json:', e);
                    }
                }

                // Build dynamic template UI
                const canvas = $('#emrDynamicFieldsCanvas');
                canvas.empty();

                data.template.sections.forEach(sec => {
                    const secCard = $(`
                        <div class="card border-0 shadow-sm mb-4 bg-white rounded-12 overflow-hidden">
                            <div class="card-header bg-light py-2 px-3 border-0">
                                <h6 class="fw-bold mb-0 text-dark small text-uppercase" style="letter-spacing: 0.5px;"><i class="bi bi-grid-fill text-primary me-2"></i>${sec.sectionName}</h6>
                            </div>
                            <div class="card-body">
                                <div class="row g-3" id="sec-fields-${sec.sectionId}"></div>
                            </div>
                        </div>
                    `);

                    const fieldsRow = secCard.find(`#sec-fields-${sec.sectionId}`);
                    sec.fields.forEach(f => {
                        const isWideField = ['Paint','RichText','ImageUpload','FileUpload'].includes(f.fieldType);
                        const col = $(`<div class="${isWideField ? 'col-md-12' : 'col-md-6'} mb-2"></div>`);
                        const isRequiredAsterisk = f.isRequired ? '<span class="text-danger">*</span>' : '';
                        const requiredAttr = f.isRequired ? 'required' : '';
                        const label = $(`<label class="form-label fw-semibold small text-muted mb-1">${f.fieldName} ${isRequiredAsterisk}</label>`);
                        col.append(label);

                        const savedVal = savedValues[f.fieldId] !== undefined ? savedValues[f.fieldId] : '';

                        // Render field based on type
                        if (f.fieldType === 'Text') {
                            col.append(`<input type="text" class="form-control form-control-sm emr-field-input" data-field-id="${f.fieldId}" data-field-name="${f.fieldName}" value="${savedVal}" ${requiredAttr} />`);
                        } 
                        else if (f.fieldType === 'TextArea') {
                            col.append(`<textarea class="form-control form-control-sm emr-field-input" data-field-id="${f.fieldId}" data-field-name="${f.fieldName}" rows="3" ${requiredAttr}>${savedVal}</textarea>`);
                        }
                        else if (f.fieldType === 'Number') {
                            col.append(`<input type="number" class="form-control form-control-sm emr-field-input" data-field-id="${f.fieldId}" data-field-name="${f.fieldName}" value="${savedVal}" ${requiredAttr} />`);
                        }
                        else if (f.fieldType === 'Date') {
                            const formattedDate = savedVal ? savedVal.split('T')[0] : '';
                            col.append(`<input type="date" class="form-control form-control-sm emr-field-input" data-field-id="${f.fieldId}" data-field-name="${f.fieldName}" value="${formattedDate}" ${requiredAttr} />`);
                        }
                        else if (f.fieldType === 'Checkbox') {
                            const isChecked = savedVal === true || savedVal === 'true' ? 'checked' : '';
                            col.append(`
                                <div class="form-check form-switch mt-1">
                                    <input class="form-check-input emr-field-input" type="checkbox" role="switch" data-field-id="${f.fieldId}" data-field-name="${f.fieldName}" ${isChecked} />
                                    <label class="form-check-label text-secondary small">Active / Enabled</label>
                                </div>
                            `);
                        }
                        else if (f.fieldType === 'Select') {
                            const sel = $(`<select class="form-select form-select-sm emr-field-input" data-field-id="${f.fieldId}" data-field-name="${f.fieldName}" ${requiredAttr}></select>`);
                            sel.append('<option value="">-- Choose Option --</option>');
                            f.options.forEach(opt => {
                                const isSel = opt.trim() === savedVal ? 'selected' : '';
                                sel.append(`<option value="${opt.trim()}" ${isSel}>${opt.trim()}</option>`);
                            });
                            col.append(sel);
                        }
                        else if (f.fieldType === 'MultiSelect') {
                            const multisel = $(`<select class="form-select form-select-sm select2-emr emr-field-input" multiple="multiple" data-field-id="${f.fieldId}" data-field-name="${f.fieldName}" ${requiredAttr}></select>`);
                            const savedList = typeof savedVal === 'string' ? savedVal.split(',') : Array.isArray(savedVal) ? savedVal : [];
                            f.options.forEach(opt => {
                                const isSel = savedList.includes(opt.trim()) ? 'selected' : '';
                                multisel.append(`<option value="${opt.trim()}" ${isSel}>${opt.trim()}</option>`);
                            });
                            col.append(multisel);
                        }
                        else if (f.fieldType === 'Investigation' || f.fieldType === 'Medication') {
                            // Clinical List AutoSuggest Component
                            const color = f.fieldType === 'Investigation' ? 'success' : 'warning';
                            const icon = f.fieldType === 'Investigation' ? 'bi-eyedropper' : 'bi-capsule';
                            const placeholder = f.fieldType === 'Investigation' ? 'Search investigations...' : 'Search medications...';
                            const isMed = f.fieldType === 'Medication';

                            // Parse freq/proc options from OptionsString JSON (Medication only)
                            let freqOpts = ['Daily', 'Weekly', 'Monthly', 'Yearly', 'Alternate Day'];
                            let procOpts = ['Before Food', 'After Food', 'After Breakfast', 'Before Breakfast', 'After Lunch', 'After Dinner', 'Before Dinner'];
                            let templateItems = '';

                            if (isMed && f.optionsString) {
                                try {
                                    const cfg = JSON.parse(f.optionsString);
                                    if (cfg.freqOptions && cfg.freqOptions.length) freqOpts = cfg.freqOptions;
                                    if (cfg.procOptions && cfg.procOptions.length) procOpts = cfg.procOptions;
                                    if (cfg.items) templateItems = cfg.items;
                                } catch(e) { /* not JSON — use defaults */ }
                            } else if (!isMed) {
                                templateItems = f.optionsString || '';
                            }

                            const containerClass = isMed
                                ? 'selected-items-container d-flex flex-column gap-1 mb-2 p-1 border rounded bg-light'
                                : 'selected-items-container d-flex flex-wrap gap-1 mb-2 p-1 border rounded bg-light';

                            const freqOptsHtml = `<option value="">-- Frequency --</option>` + freqOpts.map(o => `<option value="${o}">${o}</option>`).join('');
                            const procOptsHtml = `<option value="">-- Procedure --</option>` + procOpts.map(o => `<option value="${o}">${o}</option>`).join('');

                            const listComponent = $(`
                                <div class="p-2 border rounded bg-white shadow-xs field-row" data-field-type="${f.fieldType}" data-field-id="${f.fieldId}"
                                     data-freq-opts='${JSON.stringify(freqOpts)}' data-proc-opts='${JSON.stringify(procOpts)}'>
                                    ${isMed ? `
                                    <div class="d-flex align-items-center gap-2 mb-1 px-1">
                                        <small class="text-muted fw-semibold" style="min-width:160px;">Medicine</small>
                                        <small class="text-muted fw-semibold" style="min-width:100px;">Dose</small>
                                        <small class="text-muted fw-semibold" style="min-width:130px;">Frequency</small>
                                        <small class="text-muted fw-semibold" style="min-width:155px;">Procedure</small>
                                    </div>` : ''}
                                    <div class="${containerClass}" style="min-height: 32px;"></div>
                                    <div class="position-relative">
                                        <div class="input-group input-group-sm">
                                            <span class="input-group-text bg-light"><i class="bi ${icon} text-${color}"></i></span>
                                            <input type="text" class="form-control autosuggest-input" placeholder="${placeholder}" autocomplete="off" />
                                        </div>
                                        <div class="autosuggest-dropdown dropdown-menu w-100 p-0 border shadow-sm" style="display:none; max-height:180px; overflow-y:auto; position:absolute; z-index:1050;"></div>
                                    </div>
                                </div>
                            `);

                            // Hydrate previously saved medications/investigations from EmrDataJson
                            const hydrateSrc = savedVal || templateItems;
                            if (hydrateSrc) {
                                const items = hydrateSrc.split(',');
                                const container = listComponent.find('.selected-items-container');
                                items.forEach(itm => {
                                    const parts = itm.split('|');
                                    const itemId   = parts[0];
                                    const itemText = parts.length > 1 ? parts[1] : parts[0];
                                    const itemDose = parts.length > 2 ? parts[2] : '';
                                    const itemFreq = parts.length > 3 ? parts[3] : '';
                                    const itemProc = parts.length > 4 ? parts[4] : '';

                                    if (itemId && itemText) {
                                        if (isMed) {
                                            // Build freq/proc selects pre-selected with saved values
                                            const fq = freqOpts.map(o => `<option value="${o}"${o === itemFreq ? ' selected' : ''}>${o}</option>`).join('');
                                            const pr = procOpts.map(o => `<option value="${o}"${o === itemProc ? ' selected' : ''}>${o}</option>`).join('');
                                            const row = $(`
                                                <div class="selected-item-tag d-flex align-items-center gap-2 flex-wrap p-1 bg-white border rounded" data-item-id="${itemId}" data-item-text="${itemText}">
                                                    <span class="badge bg-warning-subtle text-warning-emphasis border border-warning-subtle">
                                                        <i class="bi bi-capsule me-1"></i>${itemText}
                                                    </span>
                                                    <input type="text" class="form-control form-control-sm item-dose-input" placeholder="Dose" value="${itemDose}" style="max-width:100px;" />
                                                    <select class="form-select form-select-sm item-freq-select" style="max-width:130px;">
                                                        <option value="">-- Frequency --</option>
                                                        ${fq}
                                                    </select>
                                                    <select class="form-select form-select-sm item-proc-select" style="max-width:155px;">
                                                        <option value="">-- Procedure --</option>
                                                        ${pr}
                                                    </select>
                                                    <button type="button" class="btn btn-sm btn-link text-danger p-0 ms-auto item-remove-btn" style="line-height:1;"><i class="bi bi-x-circle-fill"></i></button>
                                                </div>
                                            `);
                                            row.find('.item-remove-btn').on('click', function () { row.remove(); });
                                            container.append(row);
                                        } else {
                                            const tag = $(`
                                                <span class="badge bg-light text-dark border me-1 mb-1 d-inline-flex align-items-center gap-1 selected-item-tag" data-item-id="${itemId}" data-item-text="${itemText}">
                                                    ${itemText}
                                                    <button type="button" class="btn-close btn-close-dark" style="font-size:0.5rem;"></button>
                                                </span>
                                            `);
                                            tag.find('.btn-close').on('click', function () { tag.remove(); });
                                            container.append(tag);
                                        }
                                    }
                                });
                            }

                            col.empty().append(label).append(listComponent);
                            setupAutoSuggest(listComponent, f.fieldType);
                        }
                        else if (f.fieldType === 'ImageUpload') {
                            const imgHidden = $(`<input type="hidden" class="emr-field-input" data-field-id="${f.fieldId}" data-field-name="${f.fieldName}" value="" />`);
                            const hasImg = typeof savedVal === 'string' && savedVal.startsWith('data:image');
                            const imgArea = $(`
                                <div class="img-upload-area-dash border border-2 border-dashed rounded-2 d-flex flex-column align-items-center justify-content-center p-3 text-muted bg-light-subtle" style="min-height:100px;cursor:pointer;">
                                    <i class="bi bi-cloud-upload fs-3 mb-1 text-info"></i>
                                    <div class="small fw-semibold">Click to upload or drag image here</div>
                                    <div style="font-size:0.7rem;">PNG, JPG, GIF accepted</div>
                                    <img class="dash-img-preview mt-2 ${hasImg ? '' : 'd-none'} rounded" src="${hasImg ? savedVal : ''}" style="max-height:150px;max-width:100%;" />
                                    <input type="file" class="dash-img-file d-none" accept="image/*" />
                                </div>
                            `);
                            if (hasImg) imgHidden.val(savedVal);
                            imgArea.on('click', function(e) { if (!$(e.target).is(imgArea.find('.dash-img-file'))) imgArea.find('.dash-img-file').trigger('click'); });
                            imgArea.find('.dash-img-file').on('change', function() {
                                const file = this.files[0];
                                if (file && file.type.startsWith('image/')) {
                                    const reader = new FileReader();
                                    reader.onload = ev => { imgArea.find('.dash-img-preview').attr('src', ev.target.result).removeClass('d-none'); imgHidden.val(ev.target.result); };
                                    reader.readAsDataURL(file);
                                }
                            });
                            imgArea[0].addEventListener('dragover', e => { e.preventDefault(); e.stopPropagation(); });
                            imgArea[0].addEventListener('drop', function(e) {
                                e.preventDefault(); e.stopPropagation();
                                const file = e.dataTransfer.files[0];
                                if (file && file.type.startsWith('image/')) {
                                    const reader = new FileReader();
                                    reader.onload = ev => { imgArea.find('.dash-img-preview').attr('src', ev.target.result).removeClass('d-none'); imgHidden.val(ev.target.result); };
                                    reader.readAsDataURL(file);
                                }
                            });
                            col.append(imgHidden).append(imgArea);
                        }
                        else if (f.fieldType === 'Paint') {
                            const paintHidden = $(`<input type="hidden" class="emr-field-input" data-field-id="${f.fieldId}" data-field-name="${f.fieldName}" value="" />`);
                            const paintWrap = $(`
                                <div class="pd-wrapper">
                                    <div class="pd-toolbar d-flex gap-1 align-items-center flex-wrap p-2 bg-light rounded-top border border-bottom-0">
                                        <div class="btn-group btn-group-sm">
                                            <button type="button" class="btn btn-sm btn-outline-secondary pd-tool active" data-tool="pen" title="Pen"><i class="bi bi-pencil-fill"></i></button>
                                            <button type="button" class="btn btn-sm btn-outline-secondary pd-tool" data-tool="highlighter" title="Highlighter"><i class="bi bi-highlighter"></i></button>
                                            <button type="button" class="btn btn-sm btn-outline-secondary pd-tool" data-tool="line" title="Straight line"><i class="bi bi-slash-lg"></i></button>
                                            <button type="button" class="btn btn-sm btn-outline-secondary pd-tool" data-tool="arrow" title="Arrow"><i class="bi bi-arrow-right"></i></button>
                                            <button type="button" class="btn btn-sm btn-outline-secondary pd-tool" data-tool="rect" title="Rectangle"><i class="bi bi-square"></i></button>
                                            <button type="button" class="btn btn-sm btn-outline-secondary pd-tool" data-tool="filled-rect" title="Filled rectangle"><i class="bi bi-square-fill"></i></button>
                                            <button type="button" class="btn btn-sm btn-outline-secondary pd-tool" data-tool="circle" title="Ellipse"><i class="bi bi-circle"></i></button>
                                            <button type="button" class="btn btn-sm btn-outline-secondary pd-tool" data-tool="filled-circle" title="Filled ellipse"><i class="bi bi-circle-fill"></i></button>
                                            <button type="button" class="btn btn-sm btn-outline-secondary pd-tool" data-tool="text" title="Text"><i class="bi bi-type"></i></button>
                                            <button type="button" class="btn btn-sm btn-outline-secondary pd-tool" data-tool="eraser" title="Eraser"><i class="bi bi-eraser-fill"></i></button>
                                        </div>
                                        <input type="color" class="pd-color form-control form-control-color p-0" value="#000000" title="Colour" style="width:28px;height:28px;border:none;" />
                                        <select class="pd-size form-select form-select-sm" style="width:auto;">
                                            <option value="2">2 px</option>
                                            <option value="4" selected>4 px</option>
                                            <option value="8">8 px</option>
                                            <option value="14">14 px</option>
                                        </select>
                                        <button type="button" class="btn btn-sm btn-outline-secondary pd-undo-btn" title="Undo"><i class="bi bi-arrow-counterclockwise"></i></button>
                                        <button type="button" class="btn btn-sm btn-outline-secondary pd-redo-btn" title="Redo"><i class="bi bi-arrow-clockwise"></i></button>
                                        <input type="file" class="pd-bg-input d-none" accept="image/*" />
                                        <button type="button" class="btn btn-sm btn-outline-info pd-bg-btn" title="Upload background image"><i class="bi bi-image me-1"></i>BG</button>
                                        <button type="button" class="btn btn-sm btn-outline-danger pd-clear-btn ms-auto" title="Clear canvas"><i class="bi bi-trash"></i></button>
                                    </div>
                                    <div class="position-relative">
                                        <canvas class="pd-canvas border rounded-bottom w-100" height="280" style="cursor:crosshair;background:#fff;"></canvas>
                                        <input type="text" class="pd-text-input form-control form-control-sm d-none" placeholder="Type text, press Enter..." style="position:absolute;top:8px;left:8px;max-width:280px;z-index:10;" />
                                    </div>
                                </div>
                            `);
                            col.append(paintHidden).append(paintWrap);
                            const _pw = paintWrap, _ph = paintHidden, _sv = savedVal, _td = f.optionsString;
                            setTimeout(() => initDashboardPaint(_pw, _ph, _sv, _td), 80);
                        }
                        else if (f.fieldType === 'FileUpload') {
                            const fileHidden = $(`<input type="hidden" class="emr-field-input" data-field-id="${f.fieldId}" data-field-name="${f.fieldName}" value="${savedVal || ''}" />`);
                            const fileWrap = $(`
                                <div>
                                    <div class="border border-2 border-dashed rounded-2 d-flex align-items-center justify-content-between p-2 bg-light-subtle" style="cursor:pointer;">
                                        <div class="d-flex align-items-center gap-2">
                                            <i class="bi bi-folder2-open fs-5 text-secondary"></i>
                                            <div><div class="small fw-semibold">Attach files</div><div class="text-muted" style="font-size:0.7rem;">PDF, DOC, DOCX, XLS, JPG, PNG</div></div>
                                        </div>
                                        <input type="file" class="dash-file-input d-none" multiple />
                                        <button type="button" class="btn btn-sm btn-outline-secondary dash-file-btn"><i class="bi bi-folder-open me-1"></i>Browse</button>
                                    </div>
                                    <div class="dash-files-list mt-1 small">
                                        ${savedVal ? savedVal.split(',').filter(x=>x.trim()).map(fn=>`<span class="badge bg-secondary-subtle border me-1"><i class="bi bi-file-earmark me-1"></i>${fn.trim()}</span>`).join('') : ''}
                                    </div>
                                </div>
                            `);
                            fileWrap.find('.dash-file-btn').on('click', e => { e.stopPropagation(); fileWrap.find('.dash-file-input').trigger('click'); });
                            fileWrap.find('.dash-file-input').on('change', function() {
                                const files = Array.from(this.files);
                                if (files.length) {
                                    fileWrap.find('.dash-files-list').html(files.map(f => `<span class="badge bg-secondary-subtle border me-1"><i class="bi bi-file-earmark me-1"></i>${f.name}</span>`).join(''));
                                    fileHidden.val(files.map(f => f.name).join(','));
                                }
                            });
                            col.append(fileHidden).append(fileWrap);
                        }
                        else if (f.fieldType === 'RichText') {
                            const rtHidden = $(`<input type="hidden" class="emr-field-input" data-field-id="${f.fieldId}" data-field-name="${f.fieldName}" value="" />`);
                            const rtWrap = $(`
                                <div class="rt-wrapper-dash border rounded-2 overflow-hidden">
                                    <div class="rt-editor-dash" style="min-height:140px;background:#fff;"></div>
                                </div>
                            `);
                            col.append(rtHidden).append(rtWrap);
                            const _re = rtWrap.find('.rt-editor-dash')[0], _rh = rtHidden, _rv = savedVal;
                            setTimeout(() => initDashboardQuill(_re, _rh, _rv), 80);
                        }

                        fieldsRow.append(col);
                    });

                    canvas.append(secCard);
                });

                // Initialize select2 if active
                if (typeof $.fn.select2 !== 'undefined') {
                    $('.select2-emr').select2({
                        dropdownParent: $('#emrConsultationModal'),
                        theme: 'bootstrap-5',
                        width: '100%'
                    });
                }

                // Show modal
                const myModal = new bootstrap.Modal(document.getElementById('emrConsultationModal'));
                myModal.show();

            } catch (err) {
                console.error("EMR load failed:", err);
                Swal.fire('Error', 'Failed to retrieve EMR template.', 'error');
            }
        }

        // ── Media Field Init Functions ─────────────────────────────────────────
        function initDashboardPaint(wrapper, hiddenInput, savedVal, templateDefault) {
            const canvas = wrapper.find('.pd-canvas')[0];
            if (!canvas || $(canvas).data('pd-init')) return;
            $(canvas).data('pd-init', true);

            const ctx = canvas.getContext('2d');
            ctx.fillStyle = '#fff';
            ctx.fillRect(0, 0, canvas.width, canvas.height);

            // Restore: patient saved data takes priority over template default background
            const restore = (typeof savedVal === 'string' && savedVal.startsWith('data:image')) ? savedVal
                : (typeof templateDefault === 'string' && templateDefault.startsWith('data:image')) ? templateDefault : null;
            if (restore) {
                const img = new Image();
                img.onload = () => ctx.drawImage(img, 0, 0, canvas.width, canvas.height);
                img.src = restore;
                if (restore === savedVal) hiddenInput.val(savedVal);
            }

            let isDrawing = false, currentTool = 'pen';
            let startX = 0, startY = 0, lastX = 0, lastY = 0;
            let snapshot = null, history = [], redoStack = [];
            const SHAPE = new Set(['line','arrow','rect','filled-rect','circle','filled-circle']);
            const FREE  = new Set(['pen','highlighter','eraser']);

            const commit  = () => hiddenInput.val(canvas.toDataURL());
            const snap    = () => { history.push(canvas.toDataURL()); if (history.length > 30) history.shift(); redoStack = []; };
            const getPos  = e => { const r = canvas.getBoundingClientRect(); return [(e.clientX-r.left)*(canvas.width/r.width),(e.clientY-r.top)*(canvas.height/r.height)]; };
            const setStyl = () => {
                ctx.strokeStyle = currentTool === 'eraser' ? '#ffffff' : wrapper.find('.pd-color').val();
                ctx.fillStyle   = wrapper.find('.pd-color').val();
                ctx.lineWidth   = currentTool === 'highlighter' ? parseInt(wrapper.find('.pd-size').val()) * 6 : parseInt(wrapper.find('.pd-size').val());
                ctx.lineCap = 'round'; ctx.lineJoin = 'round';
                ctx.globalAlpha = currentTool === 'highlighter' ? 0.35 : 1.0;
            };
            const arrowHead = (x1, y1, x2, y2) => {
                const len = Math.max(14, Math.min(50, ctx.lineWidth * 4)), ang = Math.atan2(y2-y1, x2-x1);
                ctx.beginPath(); ctx.moveTo(x1,y1); ctx.lineTo(x2,y2);
                ctx.lineTo(x2-len*Math.cos(ang-Math.PI/6), y2-len*Math.sin(ang-Math.PI/6));
                ctx.moveTo(x2,y2); ctx.lineTo(x2-len*Math.cos(ang+Math.PI/6), y2-len*Math.sin(ang+Math.PI/6));
                ctx.stroke();
            };
            const drawSh = (x2, y2) => {
                setStyl();
                switch (currentTool) {
                    case 'line': ctx.beginPath(); ctx.moveTo(startX,startY); ctx.lineTo(x2,y2); ctx.stroke(); break;
                    case 'arrow': arrowHead(startX,startY,x2,y2); break;
                    case 'rect': ctx.strokeRect(startX,startY,x2-startX,y2-startY); break;
                    case 'filled-rect': ctx.fillRect(startX,startY,x2-startX,y2-startY); break;
                    case 'circle': { const rx=(x2-startX)/2,ry=(y2-startY)/2; ctx.beginPath(); ctx.ellipse(startX+rx,startY+ry,Math.abs(rx),Math.abs(ry),0,0,Math.PI*2); ctx.stroke(); break; }
                    case 'filled-circle': { const rx=(x2-startX)/2,ry=(y2-startY)/2; ctx.beginPath(); ctx.ellipse(startX+rx,startY+ry,Math.abs(rx),Math.abs(ry),0,0,Math.PI*2); ctx.fill(); break; }
                }
                ctx.globalAlpha = 1.0;
            };

            canvas.addEventListener('mousedown', e => {
                e.preventDefault();
                if (currentTool === 'text') {
                    const [x,y] = getPos(e), ti = wrapper.find('.pd-text-input');
                    ti.css({left:Math.min(x,canvas.width-290)+'px',top:Math.min(y,canvas.height-40)+'px'}).removeClass('d-none').focus().data({tx:x,ty:y});
                    ti.off('keydown.pd').on('keydown.pd', function(ke) {
                        if (ke.key === 'Enter') {
                            const txt = $(this).val().trim();
                            if (txt) { snap(); ctx.globalAlpha=1; ctx.font=`${parseInt(wrapper.find('.pd-size').val())*4}px Arial`; ctx.fillStyle=wrapper.find('.pd-color').val(); ctx.fillText(txt,$(this).data('tx'),$(this).data('ty')); commit(); }
                            $(this).val('').addClass('d-none');
                        }
                    }); return;
                }
                isDrawing = true; [startX,startY] = getPos(e); [lastX,lastY] = [startX,startY];
                snap();
                if (SHAPE.has(currentTool)) { snapshot = ctx.getImageData(0,0,canvas.width,canvas.height); }
                else { setStyl(); ctx.beginPath(); ctx.moveTo(startX,startY); }
            });
            canvas.addEventListener('mousemove', e => {
                if (!isDrawing) return;
                const [x,y] = getPos(e);
                if (FREE.has(currentTool)) { setStyl(); ctx.beginPath(); ctx.moveTo(lastX,lastY); ctx.lineTo(x,y); ctx.stroke(); ctx.globalAlpha=1; [lastX,lastY]=[x,y]; }
                else if (snapshot) { ctx.putImageData(snapshot,0,0); drawSh(x,y); }
            });
            canvas.addEventListener('mouseup', e => {
                if (!isDrawing) return; isDrawing=false;
                if (SHAPE.has(currentTool)) { const [x,y]=getPos(e); if(snapshot) ctx.putImageData(snapshot,0,0); drawSh(x,y); snapshot=null; }
                ctx.globalAlpha=1; commit();
            });
            canvas.addEventListener('mouseleave', () => {
                if (!isDrawing) return; isDrawing=false;
                if (snapshot) { ctx.putImageData(snapshot,0,0); if(history.length) history.pop(); snapshot=null; }
                ctx.globalAlpha=1; commit();
            });

            const cursors = {pen:'crosshair',highlighter:'crosshair',line:'crosshair',arrow:'crosshair',rect:'crosshair','filled-rect':'crosshair',circle:'crosshair','filled-circle':'crosshair',text:'text',eraser:'cell'};
            wrapper.find('.pd-tool').on('click', function() {
                wrapper.find('.pd-tool').removeClass('active'); $(this).addClass('active');
                currentTool = $(this).data('tool'); canvas.style.cursor = cursors[currentTool] || 'crosshair';
            });
            wrapper.find('.pd-undo-btn').on('click', () => {
                if (!history.length) return; redoStack.push(canvas.toDataURL()); const s=history.pop(), i=new Image();
                i.onload=()=>{ctx.fillStyle='#fff';ctx.fillRect(0,0,canvas.width,canvas.height);ctx.drawImage(i,0,0);commit();}; i.src=s;
            });
            wrapper.find('.pd-redo-btn').on('click', () => {
                if (!redoStack.length) return; history.push(canvas.toDataURL()); const s=redoStack.pop(), i=new Image();
                i.onload=()=>{ctx.fillStyle='#fff';ctx.fillRect(0,0,canvas.width,canvas.height);ctx.drawImage(i,0,0);commit();}; i.src=s;
            });
            wrapper.find('.pd-bg-btn').on('click', e => { e.stopPropagation(); wrapper.find('.pd-bg-input').trigger('click'); });
            wrapper.find('.pd-bg-input').on('change', function() {
                const file = this.files[0];
                if (file && file.type.startsWith('image/')) {
                    snap(); const reader = new FileReader();
                    reader.onload = ev => { const img=new Image(); img.onload=()=>{const sc=Math.min(canvas.width/img.width,canvas.height/img.height);ctx.fillStyle='#fff';ctx.fillRect(0,0,canvas.width,canvas.height);ctx.drawImage(img,(canvas.width-img.width*sc)/2,(canvas.height-img.height*sc)/2,img.width*sc,img.height*sc);commit();};img.src=ev.target.result;};
                    reader.readAsDataURL(file);
                }
            });
            wrapper.find('.pd-clear-btn').on('click', () => { snap(); ctx.fillStyle='#fff'; ctx.fillRect(0,0,canvas.width,canvas.height); hiddenInput.val(''); });
        }

        function initDashboardQuill(container, hiddenInput, savedVal) {
            if (!container || $(container).data('pd-quill-init')) return;
            if (typeof Quill === 'undefined') { console.warn('Quill.js not loaded'); return; }
            const quill = new Quill(container, {
                theme: 'snow',
                placeholder: 'Enter notes here...',
                modules: {
                    toolbar: [
                        [{'header':[1,2,3,false]}],
                        ['bold','italic','underline','strike'],
                        [{'color':[]},{'background':[]}],
                        [{'align':[]}],
                        [{'list':'ordered'},{'list':'bullet'}],
                        ['link'],['clean']
                    ]
                }
            });
            $(container).data('pd-quill-init', true).data('pd-quill-instance', quill);
            if (savedVal) {
                try { quill.setContents(JSON.parse(savedVal)); } catch(e) { quill.setText(savedVal); }
            }
            quill.on('text-change', () => hiddenInput.val(JSON.stringify(quill.getContents())));
        }

        // AutoSuggest dynamic engine inside Dashboard EMR modal
        function setupAutoSuggest(fieldComponent, fieldType) {
            const endpoint = fieldType === 'Investigation' ? '/EmrInvestigations/Search' : '/EmrMedications/Search';
            const suggestBox = fieldComponent.find('.autosuggest-input');
            const dropdown = fieldComponent.find('.autosuggest-dropdown');
            const container = fieldComponent.find('.selected-items-container');
            const isMed = fieldType === 'Medication';

            suggestBox.on('input', async function () {
                const q = $(this).val().trim();
                if (q.length < 1) { dropdown.hide(); return; }

                try {
                    const res = await fetch(`${endpoint}?q=${encodeURIComponent(q)}`);
                    const items = await res.json();
                    dropdown.empty();

                    if (items.length === 0) {
                        dropdown.html('<div class="dropdown-item-text text-muted small py-2">No results found</div>').show();
                        return;
                    }

                    items.forEach(item => {
                        const subtitle = isMed
                            ? (item.genericName ? `<small class="text-muted ms-1">(${item.genericName})</small>` : '')
                            : (item.category ? `<span class="badge bg-info-subtle text-info border ms-1" style="font-size:0.65rem;">${item.category}</span>` : '');

                        const li = $(`<button type="button" class="dropdown-item py-2 d-flex align-items-center gap-1">
                            <span class="fw-semibold">${item.text}</span>
                            ${subtitle}
                        </button>`);

                        li.on('click', function () {
                            // For Medication: add dose/freq row; for Investigation: add badge
                            if (isMed) {
                                if (container.find(`[data-item-id="${item.id}"]`).length === 0) {
                                    const dosePlaceholder = (item.strength || '') + (item.unit ? ' ' + item.unit : '');
                                    
                                    const freqOpts = fieldComponent.data('freq-opts') || ['Daily', 'Weekly', 'Monthly', 'Yearly', 'Alternate Day'];
                                    const procOpts = fieldComponent.data('proc-opts') || ['Before Food', 'After Food', 'After Breakfast', 'Before Breakfast', 'After Lunch', 'After Dinner', 'Before Dinner'];
                                    const fq = freqOpts.map(o => `<option value="${o}">${o}</option>`).join('');
                                    const pr = procOpts.map(o => `<option value="${o}">${o}</option>`).join('');

                                    const row = $(`
                                        <div class="selected-item-tag d-flex align-items-center gap-2 flex-wrap p-1 bg-white border rounded" data-item-id="${item.id}" data-item-text="${item.text}">
                                            <span class="badge bg-warning-subtle text-warning-emphasis border border-warning-subtle">
                                                <i class="bi bi-capsule me-1"></i>${item.text}
                                            </span>
                                            <input type="text" class="form-control form-control-sm item-dose-input" placeholder="${dosePlaceholder ? 'Dose (e.g. ' + dosePlaceholder.trim() + ')' : 'Dose'}" style="max-width:100px;" />
                                            <select class="form-select form-select-sm item-freq-select" style="max-width:130px;">
                                                <option value="">-- Frequency --</option>
                                                ${fq}
                                            </select>
                                            <select class="form-select form-select-sm item-proc-select" style="max-width:155px;">
                                                <option value="">-- Procedure --</option>
                                                ${pr}
                                            </select>
                                            <button type="button" class="btn btn-sm btn-link text-danger p-0 ms-auto item-remove-btn" style="line-height:1;"><i class="bi bi-x-circle-fill"></i></button>
                                        </div>
                                    `);
                                    row.find('.item-remove-btn').on('click', function () { row.remove(); });
                                    container.append(row);
                                }
                            } else {
                                if (container.find(`[data-item-id="${item.id}"]`).length === 0) {
                                    const tag = $(`
                                        <span class="badge bg-light text-dark border me-1 mb-1 d-inline-flex align-items-center gap-1 selected-item-tag" data-item-id="${item.id}" data-item-text="${item.text}">
                                            ${item.text}
                                            <button type="button" class="btn-close btn-close-dark" style="font-size:0.5rem;"></button>
                                        </span>
                                    `);
                                    tag.find('.btn-close').on('click', function () { tag.remove(); });
                                    container.append(tag);
                                }
                            }
                            suggestBox.val('');
                            dropdown.hide();
                        });
                        dropdown.append(li);
                    });

                    dropdown.show();
                } catch (e) {
                    console.error('AutoSuggest error:', e);
                }
            });

            // Close dropdown on outside click
            $(document).on('click.autosuggest-dashboard', function (e) {
                if (!fieldComponent[0].contains(e.target)) dropdown.hide();
            });
        }

        async function saveEMRRecord() {
            const opdServiceId = $('#emrOPDServiceId').val();
            if (!opdServiceId) return;

            // Collect dynamic EMR fields value
            const emrData = {};
            
            // Loop through dynamic field inputs
            $('.emr-field-input').each(function() {
                const id = $(this).attr('data-field-id');
                if (!id) return;
                
                if ($(this).attr('type') === 'checkbox') {
                    emrData[id] = $(this).is(':checked');
                } else if ($(this).prop('multiple')) {
                    const vals = $(this).val();
                    emrData[id] = vals ? vals.join(',') : '';
                } else {
                    emrData[id] = $(this).val();
                }
            });

            // Loop through medication / investigation list components
            $('#emrDynamicFieldsCanvas .field-row').each(function() {
                const id = $(this).attr('data-field-id');
                if (!id) return;
                const fieldType = $(this).attr('data-field-type');
                const selected = [];
                $(this).find('.selected-item-tag').each(function() {
                    const itemId = $(this).attr('data-item-id');
                    const itemText = $(this).attr('data-item-text');
                    if (fieldType === 'Medication') {
                        const dose = $(this).find('.item-dose-input').val().trim();
                        const freq = $(this).find('.item-freq-select').val().trim();
                        const proc = $(this).find('.item-proc-select').val().trim();
                        selected.push(itemId + '|' + itemText + '|' + dose + '|' + freq + '|' + proc);
                    } else {
                        selected.push(itemId + '|' + itemText);
                    }
                });
                emrData[id] = selected.join(',');
            });

            const req = {
                OPDServiceId: parseInt(opdServiceId),
                PatientId: parseInt($('#emrPatientId').val()),
                DoctorId: parseInt($('#emrDoctorId').val()),
                TemplateId: parseInt($('#emrTemplateId').val()),
                OPDBillNo: $('#emrOPDBillNo').val(),
                PatientCode: $('#emrPatientCode').val(),
                PatientName: $('#emrPatientName').val(),
                Gender: $('#emrGender').val(),
                Age: $('#emrAge').val()?.replace(' Yrs', ''),
                MobileNumber: $('#emrMobileNumber').val(),
                VisitType: $('#emrVisitType').val(),
                ConsultationType: $('#emrConsultationType').val(),
                EmrDataJson: JSON.stringify(emrData),
                ReferToSpecialityId: parseInt($('#emrReferSpeciality').val()) || null,
                ReferToDoctorId: parseInt($('#emrReferDoctor').val()) || null,
                FollowUpDate: $('#emrFollowUpDate').val() || null
            };
            const referFollowUpError = emrReferValidate();
            if (referFollowUpError) { Swal.fire('Check the referral / follow-up', referFollowUpError, 'warning'); return; }

            Swal.fire({
                title: 'Saving EMR Record...',
                allowOutsideClick: false,
                didOpen: () => {
                    Swal.showLoading();
                }
            });

            try {
                const res = await fetch('/OPD/SavePatientConsultation', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify(req)
                });
                const result = await res.json();
                Swal.close();

                if (result.success) {
                    Swal.fire({
                        icon: 'success',
                        title: 'Saved Successfully',
                        text: result.message,
                        timer: 2000,
                        showConfirmButton: false
                    });
                    
                    // Close the modal
                    const modalEl = document.getElementById('emrConsultationModal');
                    const modal = bootstrap.Modal.getInstance(modalEl);
                    if (modal) modal.hide();
                    
                    // Refresh queue to show updated status
                    fetchQueue();
                    clearActivePatient();
                } else {
                    Swal.fire('Error', result.message, 'error');
                }
            } catch (err) {
                console.error(err);
                Swal.close();
                Swal.fire('Error', 'An unexpected error occurred while saving EMR.', 'error');
            }
        }

        // ── Refer To Doctor (speciality -> doctor) and Follow-Up Date - SQLScripts/2229 ──────────────────────────
        let _emrReferDoctorId = null;   // consulting doctor (left out of the referral list)
        const pad2 = n => String(n).padStart(2, '0');
        const isoDate = d => d.getFullYear() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate());
        function emrPicker($s, action) {
            if (typeof $.fn.selectpicker === 'undefined') return;
            if (action === 'init') { if (!$s.data('selectpicker')) $s.selectpicker(); else $s.selectpicker('refresh'); }
            else $s.selectpicker(action);
        }
        async function emrReferLoad(doctorId, saved) {
            _emrReferDoctorId = parseInt(doctorId) || null;
            const $sp = $('#emrReferSpeciality'), $dr = $('#emrReferDoctor');
            $sp.find('option:not(:first)').remove();
            $dr.empty().prop('disabled', true);
            try {
                const res = await fetch(`/OPD/EmrReferSpecialities?excludeDoctorId=${_emrReferDoctorId || ''}`);
                const rows = res.ok ? await res.json() : [];
                rows.forEach(r => $sp.append(new Option(r.name, r.id)));
            } catch { /* the referral stays optional */ }
            $sp.val(saved?.referToSpecialityId ? String(saved.referToSpecialityId) : '');
            emrPicker($sp, 'init');
            await emrReferDoctors(saved?.referToDoctorId);
            emrPicker($dr, 'init');

            // follow-up date: tomorrow .. one year ahead
            const t = new Date(), min = new Date(t.getFullYear(), t.getMonth(), t.getDate() + 1), max = new Date(t.getFullYear() + 1, t.getMonth(), t.getDate());
            $('#emrFollowUpDate').attr({ min: isoDate(min), max: isoDate(max) })
                .val(saved?.followUpDate ? String(saved.followUpDate).substring(0, 10) : '');
            emrFollowUpHint();
        }
        let _emrReferDoctorsSeq = 0;   // only the latest load fills the list (loads can overlap)
        async function emrReferDoctors(selectId) {
            const seq = ++_emrReferDoctorsSeq;
            const $dr = $('#emrReferDoctor'), sid = parseInt($('#emrReferSpeciality').val()) || 0;
            if (!sid) { $dr.empty().prop('disabled', true).attr('title', 'Select a speciality first'); emrPicker($dr, 'refresh'); return; }
            try {
                const res = await fetch(`/OPD/EmrReferDoctors?specialityId=${sid}&excludeDoctorId=${_emrReferDoctorId || ''}`);
                const rows = res.ok ? await res.json() : [];
                if (seq !== _emrReferDoctorsSeq) return;   // a newer load is on its way
                $dr.empty();
                $dr.append(new Option('— Select doctor —', ''));
                rows.forEach(r => $dr.append(new Option(r.name + (r.isPrimary ? '' : ' (secondary speciality)'), r.id)));
                $dr.prop('disabled', rows.length === 0).attr('title', rows.length ? 'Search doctor...' : 'No doctor in this speciality');
                $dr.val(selectId ? String(selectId) : (rows.length === 1 ? String(rows[0].id) : ''));
            } catch { if (seq === _emrReferDoctorsSeq) $dr.empty().prop('disabled', true); }
            if (seq === _emrReferDoctorsSeq) emrPicker($dr, 'refresh');
        }
        function emrReferValidate() {
            const sid = parseInt($('#emrReferSpeciality').val()) || 0, did = parseInt($('#emrReferDoctor').val()) || 0;
            if (sid && !did) return 'Select the doctor to refer to, or set the speciality back to "No referral".';
            const f = $('#emrFollowUpDate').val();
            if (f) {
                if (f < $('#emrFollowUpDate').attr('min')) return 'The follow-up date must be after today.';
                if (f > $('#emrFollowUpDate').attr('max')) return 'The follow-up date can be at most one year ahead.';
            }
            return null;
        }
        function emrFollowUpHint() {
            const v = $('#emrFollowUpDate').val(), $h = $('#emrFollowUpHint');
            if (!v) { $h.text(''); return; }
            const d = new Date(v + 'T00:00:00'), t = new Date(); t.setHours(0, 0, 0, 0);
            const days = Math.round((d - t) / 86400000);
            $h.html(days > 0 ? `<i class="bi bi-calendar-event me-1"></i>In ${days} day${days === 1 ? '' : 's'} &middot; ${d.toLocaleDateString('en-GB', { weekday: 'short', day: '2-digit', month: 'short', year: 'numeric' })}` : '');
        }
        function emrReferPrintText() {
            const did = parseInt($('#emrReferDoctor').val()) || 0;
            if (!did) return '';
            const doc = $('#emrReferDoctor option:selected').text().replace(' (secondary speciality)', '');
            const sp = $('#emrReferSpeciality option:selected').text();
            return `${doc} &mdash; ${sp}`;
        }
        function emrFollowUpPrintText() {
            const v = $('#emrFollowUpDate').val();
            return v ? new Date(v + 'T00:00:00').toLocaleDateString('en-GB', { day: '2-digit', month: 'short', year: 'numeric' }) : '';
        }
        $(document).on('change', '#emrReferSpeciality', function () { emrReferDoctors(null); });
        $(document).on('change input', '#emrFollowUpDate', emrFollowUpHint);
        $(document).on('click', '#btnClearFollowUp', () => { $('#emrFollowUpDate').val(''); emrFollowUpHint(); });
        $(document).on('click', '#emrFollowUpQuick [data-days]', function () {
            const d = new Date(); d.setDate(d.getDate() + parseInt($(this).data('days')));
            $('#emrFollowUpDate').val(isoDate(d)); emrFollowUpHint();
        });

        function printEMRRecord() {
            const name = $('#emrPatientName').val();
            const patientCode = $('#emrPatientCode').val();
            const opdBillNo = $('#emrOPDBillNo').val();
            const gender = $('#emrGender').val();
            const age = $('#emrAge').val();
            const mobileNumber = $('#emrMobileNumber').val();
            const visitDate = $('#emrVisitDate').val() || new Date().toLocaleDateString();
            const visitType = $('#emrVisitType option:selected').text();
            const consultationType = $('#emrConsultationType option:selected').text();
            const referText = emrReferPrintText();
            const followUpText = emrFollowUpPrintText();

            const doctorSelect = document.getElementById('ddlDoctorDashboard');
            const doctorName = doctorSelect?.selectedOptions[0]?.text?.split(' (')[0] || 'Consulting Doctor';

            // Gather all sections and field values
            let dynamicHtml = '';
            $('#emrDynamicFieldsCanvas .card').each(function() {
                const secName = $(this).find('.card-header').text().trim();
                let fieldItems = '';
                
                $(this).find('.emr-field-input').each(function() {
                    const fieldName = $(this).closest('div').find('label').text().replace('*', '').trim();
                    let val = '';
                    
                    if ($(this).attr('type') === 'checkbox') {
                        val = $(this).is(':checked') ? 'Active' : 'Inactive';
                    } else {
                        val = $(this).val() || '';
                    }
                    
                    if (val && val !== 'N/A' && val !== 'None') {
                        fieldItems += `
                            <div class="field-item">
                                <span class="field-lbl">${fieldName}:</span>
                                <span class="field-val">${val}</span>
                            </div>
                        `;
                    }
                });

                $(this).find('.field-row').each(function() {
                    const fieldType = $(this).attr('data-field-type');
                    const fieldName = $(this).closest('div').find('label').text().replace('*', '').trim();

                    if (fieldType === 'Medication') {
                        // Build a table of medications with Dose and Frequency
                        const medRows = [];
                        $(this).find('.selected-item-tag').each(function() {
                            const medName = $(this).attr('data-item-text') || '';
                            const dose = $(this).find('.item-dose-input').val().trim();
                            const freq = $(this).find('.item-freq-select').val().trim();
                            const proc = $(this).find('.item-proc-select').val().trim();
                            if (medName) {
                                medRows.push({ name: medName, dose: dose, freq: freq, proc: proc });
                            }
                        });
                        if (medRows.length > 0) {
                            let tableHtml = `
                                <table style="width:100%;border-collapse:collapse;font-size:12px;margin-top:4px;">
                                    <thead>
                                        <tr style="background:#f0f0f0;">
                                            <th style="border:1px solid #ddd;padding:5px 8px;text-align:left;">#</th>
                                            <th style="border:1px solid #ddd;padding:5px 8px;text-align:left;">Medicine</th>
                                            <th style="border:1px solid #ddd;padding:5px 8px;text-align:left;">Dose</th>
                                            <th style="border:1px solid #ddd;padding:5px 8px;text-align:left;">Frequency</th>
                                            <th style="border:1px solid #ddd;padding:5px 8px;text-align:left;">Procedure</th>
                                        </tr>
                                    </thead>
                                    <tbody>`;
                            medRows.forEach((m, idx) => {
                                tableHtml += `<tr>
                                    <td style="border:1px solid #ddd;padding:5px 8px;">${idx + 1}</td>
                                    <td style="border:1px solid #ddd;padding:5px 8px;font-weight:500;">${m.name}</td>
                                    <td style="border:1px solid #ddd;padding:5px 8px;">${m.dose || '—'}</td>
                                    <td style="border:1px solid #ddd;padding:5px 8px;">${m.freq || '—'}</td>
                                    <td style="border:1px solid #ddd;padding:5px 8px;">${m.proc || '—'}</td>
                                </tr>`;
                            });
                            tableHtml += `</tbody></table>`;
                            fieldItems += `
                                <div class="field-item" style="flex-direction:column;align-items:flex-start;">
                                    <span class="field-lbl">${fieldName}:</span>
                                    ${tableHtml}
                                </div>
                            `;
                        }
                    } else {
                        // Investigation or other list types — flat comma list
                        const selectedTags = [];
                        $(this).find('.selected-item-tag').each(function() {
                            selectedTags.push($(this).attr('data-item-text'));
                        });
                        const val = selectedTags.length > 0 ? selectedTags.join(', ') : '';
                        if (val && val !== 'N/A' && val !== 'None') {
                            fieldItems += `
                                <div class="field-item">
                                    <span class="field-lbl">${fieldName}:</span>
                                    <span class="field-val">${val}</span>
                                </div>
                            `;
                        }
                    }
                });

                if (fieldItems) {
                    dynamicHtml += `
                        <div class="clinical-section">
                            <div class="section-title">${secName}</div>
                            <div class="section-content">
                                ${fieldItems}
                            </div>
                        </div>
                    `;
                }
            });

            // Gather vitals values
            const bp = $('#vitalBP').text() || '--/--';
            const pulse = $('#vitalPulse').text() || '--';
            const temp = $('#vitalTemp').text() || '--';
            const spo2 = $('#vitalSpO2').text() || '--';
            const weight = $('#vitalWeight').text() || '--';
            const glucose = $('#vitalGlucose').text() || '--';

            const printWindow = window.open('', '_blank', 'width=900,height=1000');
            const dateStr = new Date().toLocaleString();

            const htmlContent = `
                <!DOCTYPE html>
                <` + `html>
                <` + `head>
                    <title>Prescription - ${name}</title>
                    <style>
                        @import url('/css/fonts.css');
                        @page { size: A4; margin: 15mm; }
                        body {
                            font-family: 'Roboto', sans-serif;
                            color: #111;
                            margin: 0;
                            padding: 0;
                            line-height: 1.4;
                            background: white;
                            font-size: 13px;
                        }
                        .header {
                            display: flex;
                            justify-content: space-between;
                            align-items: flex-end;
                            border-bottom: 3px solid #0d6efd;
                            padding-bottom: 15px;
                            margin-bottom: 15px;
                        }
                        .clinic-info h1 {
                            font-size: 26px;
                            font-weight: 700;
                            color: #0d6efd;
                            margin: 0 0 5px 0;
                            text-transform: uppercase;
                            letter-spacing: 1px;
                        }
                        .clinic-info p {
                            margin: 0;
                            color: #555;
                            font-size: 12px;
                        }
                        .doc-info {
                            text-align: right;
                        }
                        .doc-info h2 {
                            font-size: 20px;
                            font-weight: 700;
                            color: #212529;
                            margin: 0 0 4px 0;
                        }
                        .doc-info p {
                            margin: 0;
                            color: #555;
                            font-size: 12px;
                        }
                        .patient-bar {
                            display: grid;
                            grid-template-columns: repeat(4, 1fr);
                            gap: 10px;
                            background: #f8f9fa;
                            border: 1px solid #dee2e6;
                            padding: 12px 15px;
                            border-radius: 6px;
                            margin-bottom: 25px;
                            font-size: 13px;
                        }
                        .p-item span {
                            display: block;
                            font-size: 11px;
                            text-transform: uppercase;
                            color: #6c757d;
                            font-weight: 700;
                            margin-bottom: 2px;
                        }
                        .p-item strong {
                            color: #212529;
                            font-size: 14px;
                        }
                        .main-layout {
                            display: flex;
                            gap: 25px;
                            align-items: flex-start;
                        }
                        .left-col {
                            width: 32%;
                            border-right: 1px dashed #dee2e6;
                            padding-right: 25px;
                        }
                        .right-col {
                            width: 68%;
                        }
                        .rx-symbol {
                            font-size: 48px;
                            font-family: serif;
                            font-weight: bold;
                            color: #212529;
                            line-height: 1;
                            margin-bottom: 20px;
                        }
                        .vitals-box {
                            background: #fff;
                            border: 1px solid #e9ecef;
                            border-radius: 6px;
                            padding: 12px;
                            margin-bottom: 20px;
                        }
                        .vitals-box h3 {
                            font-size: 14px;
                            margin: 0 0 10px 0;
                            text-transform: uppercase;
                            color: #495057;
                            border-bottom: 1px solid #e9ecef;
                            padding-bottom: 5px;
                        }
                        .v-item {
                            display: flex;
                            justify-content: space-between;
                            margin-bottom: 6px;
                            font-size: 13px;
                        }
                        .v-item span {
                            color: #6c757d;
                        }
                        .v-item strong {
                            color: #212529;
                        }
                        .clinical-section {
                            margin-bottom: 25px;
                            page-break-inside: avoid;
                        }
                        .section-title {
                            font-size: 14px;
                            font-weight: 700;
                            text-transform: uppercase;
                            color: #0d6efd;
                            margin-bottom: 10px;
                            border-bottom: 1px solid #e9ecef;
                            padding-bottom: 4px;
                        }
                        .section-content {
                            display: grid;
                            grid-template-columns: 1fr;
                            gap: 10px;
                        }
                        .field-item {
                            margin-bottom: 2px;
                        }
                        .field-lbl {
                            font-weight: 500;
                            color: #495057;
                            display: inline-block;
                            min-width: 130px;
                        }
                        .field-val {
                            color: #212529;
                        }
                        .footer {
                            margin-top: 50px;
                            display: flex;
                            justify-content: space-between;
                            align-items: flex-end;
                            page-break-inside: avoid;
                        }
                        .signature {
                            text-align: center;
                            width: 200px;
                            border-top: 1px solid #212529;
                            padding-top: 8px;
                            font-weight: 700;
                            margin-top: 60px;
                        }
                        .disclaimer {
                            text-align: center;
                            font-size: 10px;
                            color: #adb5bd;
                            border-top: 1px solid #dee2e6;
                            margin-top: 40px;
                            padding-top: 10px;
                        }
                        @media print {
                            .main-layout { display: flex; }
                        }
                    </style>
                <` + `/head>
                <` + `body>
                    
                    <!-- Header -->
                    <div class="header">
                        <div class="clinic-info">
                            <h1>eClinicPlus+</h1>
                            <p>Premium Healthcare Services<br/>123 Health Avenue, Medical District<br/>Contact: +91-9876543210 | info@eclinicplus.com</p>
                        </div>
                        <div class="doc-info">
                            <h2>${doctorName}</h2>
                            <p>Consulting Specialist</p>
                            <p>Reg No: MED-7890123</p>
                        </div>
                    </div>

                    <!-- Patient Info Bar -->
                    <div class="patient-bar">
                        <div class="p-item"><span>Patient Name</span><strong>${name}</strong></div>
                        <div class="p-item"><span>Age / Gender</span><strong>${age} / ${gender}</strong></div>
                        <div class="p-item"><span>Date</span><strong>${visitDate}</strong></div>
                        <div class="p-item"><span>OPD Bill No</span><strong>${opdBillNo}</strong></div>
                        
                        <div class="p-item"><span>Patient ID</span><strong>${patientCode}</strong></div>
                        <div class="p-item"><span>Contact</span><strong>${mobileNumber}</strong></div>
                        <div class="p-item"><span>Visit Type</span><strong>${visitType}</strong></div>
                        <div class="p-item"><span>Consult Type</span><strong>${consultationType}</strong></div>
                    </div>
                    ${referText ? `<div style="margin:-6px 0 18px;padding:10px 14px;border:1px solid #c7d2fe;border-left:4px solid #4f46e5;border-radius:6px;background:#eef2ff;font-size:13px;">
                        <span style="font-size:11px;text-transform:uppercase;color:#4338ca;font-weight:700;">Referred to</span><br/><strong>${referText}</strong></div>` : ''}

                    <!-- Main Body Layout -->
                    <div class="main-layout">
                        <!-- Left Column (Vitals & Short notes) -->
                        <div class="left-col">
                            <div class="vitals-box">
                                <h3>Patient Vitals</h3>
                                <div class="v-item"><span>BP</span><strong>${bp}</strong></div>
                                <div class="v-item"><span>Pulse</span><strong>${pulse} bpm</strong></div>
                                <div class="v-item"><span>Temp</span><strong>${temp} °F</strong></div>
                                <div class="v-item"><span>SpO2</span><strong>${spo2}%</strong></div>
                                <div class="v-item"><span>Weight</span><strong>${weight} kg</strong></div>
                                <div class="v-item"><span>Sugar(RBS)</span><strong>${glucose}</strong></div>
                            </div>
                        </div>

                        <!-- Right Column (Rx & Main Details) -->
                        <div class="right-col">
                            <div class="rx-symbol">℞</div>
                            ${dynamicHtml}
                        </div>
                    </div>

                    <!-- Footer -->
                    <div class="footer">
                        <div>
                            <strong>Follow-up Date:</strong> ${followUpText || '_______________________'}<br/><br/>
                        </div>
                        <div class="signature">
                            ${doctorName}<br/>
                            <span style="font-size:11px; font-weight:normal; color:#6c757d;">Authorized Signature</span>
                        </div>
                    </div>
                    
                    <div class="disclaimer">
                        This is a computer-generated prescription. Not valid for medico-legal purposes. Please bring this prescription on your next visit.
                    </div>
                    
                    <` + `script>
                        window.onload = function() {
                            setTimeout(function() { window.print(); }, 500);
                        };
                    <` + `/script>
                <` + `/body>
                <` + `/html>
            `;
            printWindow.document.write(htmlContent);
            printWindow.document.close();
        }

        // Initialize lists on DOM content loaded
        document.addEventListener('DOMContentLoaded', () => {
            // Manually initialize bootstrap-select to prevent auto-init duplication issues
            if (typeof $.fn.selectpicker !== 'undefined') {
                $('.selectpicker-custom').selectpicker();
            }
            paintGreeting();
            fetchQueue();
            updateRoomBadge();
            toggleAutoRefresh();

            // Bind EMR Action events
            $('#btnSaveEmrRecord').on('click', saveEMRRecord);
            $('#btnPrintEmrRecord').on('click', printEMRRecord);
        });
    
