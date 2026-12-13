/* Moved from Views/DoctorSchedules/Configure.cshtml (CS8103 room). Server values: window.DoctorSchedulePage. */
        const scheduleModal = new bootstrap.Modal(document.getElementById('scheduleModal'));
        const exceptionModal = new bootstrap.Modal(document.getElementById('exceptionModal'));

        function getDayTheme(d) {
            const container = document.getElementById('config-page-container');
            const isDark = container && container.classList.contains('dark-mode');
            const themes = {
                1: { name: 'Mon', color: '#818cf8', bg: isDark ? '#1e1b4b' : '#f5f3ff', border: isDark ? '#312e81' : '#c7d2fe', text: isDark ? '#e0e7ff' : '#4f46e5' },
                2: { name: 'Tue', color: '#2dd4bf', bg: isDark ? '#042f2e' : '#f0fdfa', border: isDark ? '#115e59' : '#99f6e4', text: isDark ? '#ccfbf1' : '#0f766e' },
                3: { name: 'Wed', color: '#34d399', bg: isDark ? '#022c22' : '#ecfdf5', border: isDark ? '#064e3b' : '#a7f3d0', text: isDark ? '#d1fae5' : '#047857' },
                4: { name: 'Thu', color: '#fbbf24', bg: isDark ? '#451a03' : '#fffbeb', border: isDark ? '#78350f' : '#fde68a', text: isDark ? '#fef3c7' : '#b45309' },
                5: { name: 'Fri', color: '#a78bfa', bg: isDark ? '#2e1065' : '#faf5ff', border: isDark ? '#4c1d95' : '#e9d5ff', text: isDark ? '#f3e8ff' : '#6d28d9' },
                6: { name: 'Sat', color: '#fb7185', bg: isDark ? '#4c0519' : '#fff1f2', border: isDark ? '#881337' : '#fecdd3', text: isDark ? '#ffe4e6' : '#be123c' },
                0: { name: 'Sun', color: '#38bdf8', bg: isDark ? '#082f49' : '#f0f9ff', border: isDark ? '#0c4a6e' : '#bae6fd', text: isDark ? '#e0f2fe' : '#0369a1' }
            };
            return themes[d];
        }

        // Local arrays to hold schedules and exceptions
        const existingSchedules = [];
        let currentSchedules = [];
        let currentExceptions = [];

        // Formatting Helpers
        function formatTimeSpan(timeSpanStr) {
            if (!timeSpanStr) return '';
            const parts = timeSpanStr.split(':');
            let hours = parseInt(parts[0]);
            const minutes = parts[1] || '00';
            const ampm = hours >= 12 ? 'PM' : 'AM';
            hours = hours % 12;
            hours = hours ? hours : 12;
            return `${hours.toString().padStart(2, '0')}:${minutes} ${ampm}`;
        }

        function formatDate(dateStr) {
            if (!dateStr) return '';
            const date = new Date(dateStr);
            const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
            return `${months[date.getMonth()]} ${date.getDate().toString().padStart(2, '0')}, ${date.getFullYear()}`;
        }

        function formatDateISO(dateStr) {
            if (!dateStr) return '';
            const date = new Date(dateStr);
            const yyyy = date.getFullYear();
            const mm = (date.getMonth() + 1).toString().padStart(2, '0');
            const dd = date.getDate().toString().padStart(2, '0');
            return `${yyyy}-${mm}-${dd}`;
        }

        // Setup Day Pill buttons click listeners
        document.querySelectorAll('.day-pill-btn').forEach(btn => {
            btn.addEventListener('click', function() {
                const val = this.getAttribute('data-value');
                const option = document.querySelector(`#DayOfWeek option[value="${val}"]`);
                if (option) {
                    option.selected = !option.selected;
                    updateDaySelectorUI();
                    checkScheduleOverlaps();
                }
            });
        });

        // Setup live calculations and overlap check listeners
        document.getElementById('StartTime').addEventListener('change', checkScheduleOverlaps);
        document.getElementById('EndTime').addEventListener('change', checkScheduleOverlaps);
        document.getElementById('SlotDurationMinutes').addEventListener('input', checkScheduleOverlaps);
        document.getElementById('MaxPatientsPerSlot').addEventListener('input', checkScheduleOverlaps);
        document.getElementById('EffectiveFrom').addEventListener('change', checkScheduleOverlaps);
        document.getElementById('EffectiveTo').addEventListener('change', checkScheduleOverlaps);

        function updateDaySelectorUI() {
            const select = document.getElementById('DayOfWeek');
            const selectedValues = Array.from(select.selectedOptions).map(opt => opt.value);
            
            document.querySelectorAll('.day-pill-btn').forEach(btn => {
                const value = btn.getAttribute('data-value');
                if (selectedValues.includes(value)) {
                    btn.classList.remove('btn-outline-primary');
                    btn.classList.add('btn-primary', 'active');
                } else {
                    btn.classList.remove('btn-primary', 'active');
                    btn.classList.add('btn-outline-primary');
                }
            });
        }

        function selectPresetDays(preset) {
            const select = document.getElementById('DayOfWeek');
            Array.from(select.options).forEach(opt => {
                const val = parseInt(opt.value);
                if (preset === 'weekdays') {
                    opt.selected = (val >= 1 && val <= 5);
                } else if (preset === 'weekends') {
                    opt.selected = (val === 6 || val === 0);
                } else if (preset === 'clear') {
                    opt.selected = false;
                }
            });
            updateDaySelectorUI();
            checkScheduleOverlaps();
        }

        function switchScheduleView(view) {
            if (view === 'table') {
                document.getElementById('schedule-table-view').classList.remove('d-none');
                document.getElementById('schedule-calendar-view').classList.add('d-none');
            } else {
                document.getElementById('schedule-table-view').classList.add('d-none');
                document.getElementById('schedule-calendar-view').classList.remove('d-none');
            }
        }

        function parseTimeToMinutes(timeStr) {
            if (!timeStr) return 0;
            const parts = timeStr.split(':');
            return parseInt(parts[0]) * 60 + parseInt(parts[1]);
        }

        function formatTimeStr(timeStr) {
            if (!timeStr) return '';
            const parts = timeStr.split(':');
            let hours = parseInt(parts[0]);
            const minutes = parts[1];
            const ampm = hours >= 12 ? 'PM' : 'AM';
            hours = hours % 12;
            hours = hours ? hours : 12; 
            return `${hours.toString().padStart(2, '0')}:${minutes} ${ampm}`;
        }

        function checkScheduleOverlaps() {
            const scheduleId = parseInt(document.getElementById('ScheduleId').value);
            const startVal = document.getElementById('StartTime').value;
            const endVal = document.getElementById('EndTime').value;
            const durationVal = parseInt(document.getElementById('SlotDurationMinutes').value) || 0;
            const maxSlotVal = parseInt(document.getElementById('MaxPatientsPerSlot').value) || 0;
            const effFromVal = document.getElementById('EffectiveFrom').value;
            const effToVal = document.getElementById('EffectiveTo').value;

            const calcAlert = document.getElementById('schedule-calc-alert');
            const calcText = document.getElementById('schedule-calc-text');
            const overlapAlert = document.getElementById('schedule-overlap-alert');
            const overlapText = document.getElementById('schedule-overlap-text');
            const saveBtn = document.querySelector('button[onclick="saveSchedule()"]');

            calcAlert.classList.add('d-none');
            calcAlert.classList.remove('d-flex');
            overlapAlert.classList.add('d-none');
            overlapAlert.classList.remove('d-flex');
            saveBtn.disabled = false;

            if (!startVal || !endVal) return;

            const startMin = parseTimeToMinutes(startVal);
            const endMin = parseTimeToMinutes(endVal);

            if (endMin <= startMin) {
                overlapAlert.classList.remove('d-none');
                overlapAlert.classList.add('d-flex');
                overlapText.innerHTML = "<strong>Error:</strong> End Time must be strictly after Start Time.";
                saveBtn.disabled = true;
                return;
            }

            // Calculations
            if (durationVal > 0 && maxSlotVal > 0) {
                const totalMinutes = endMin - startMin;
                const slotsCount = Math.floor(totalMinutes / durationVal);
                const maxSession = slotsCount * maxSlotVal;
                
                calcText.innerHTML = `Session duration: <strong>${Math.floor(totalMinutes/60)}h ${totalMinutes%60}m</strong>. Generates <strong>${slotsCount} slots</strong> (Max ${maxSession} patients/session).`;
                calcAlert.classList.remove('d-none');
                calcAlert.classList.add('d-flex');
            }

            // Overlaps
            const select = document.getElementById('DayOfWeek');
            const selectedDays = Array.from(select.selectedOptions).map(opt => parseInt(opt.value));
            if (selectedDays.length === 0 || !effFromVal) return;

            const newEffFrom = new Date(effFromVal);
            const newEffTo = effToVal ? new Date(effToVal) : null;

            let overlapFound = false;
            let overlapMsg = "";

            for (const s of existingSchedules) {
                if (!s.isActive || s.scheduleId === scheduleId) continue;

                if (selectedDays.includes(s.dayOfWeek)) {
                    const existStart = parseTimeToMinutes(s.startTimeStr);
                    const existEnd = parseTimeToMinutes(s.endTimeStr);

                    const hasTimeOverlap = (startMin >= existStart && startMin < existEnd) ||
                                           (endMin > existStart && endMin <= existEnd) ||
                                           (startMin <= existStart && endMin >= existEnd);

                    if (hasTimeOverlap) {
                        const existEffFrom = new Date(s.effectiveFromStr);
                        const existEffTo = s.effectiveToStr ? new Date(s.effectiveToStr) : null;

                        const hasDateOverlap = (existEffTo === null || existEffTo >= newEffFrom) &&
                                               (newEffTo === null || existEffFrom <= newEffTo);

                        if (hasDateOverlap) {
                            const daysMap = {1: 'Monday', 2: 'Tuesday', 3: 'Wednesday', 4: 'Thursday', 5: 'Friday', 6: 'Saturday', 0: 'Sunday'};
                            overlapFound = true;
                            overlapMsg = `Overlaps with active schedule on <strong>${daysMap[s.dayOfWeek]}</strong> (${formatTimeStr(s.startTimeStr)} - ${formatTimeStr(s.endTimeStr)}).`;
                            break;
                        }
                    }
                }
            }

            if (overlapFound) {
                overlapText.innerHTML = `<strong>Overlap Warning:</strong> ${overlapMsg}`;
                overlapAlert.classList.remove('d-none');
                overlapAlert.classList.add('d-flex');
                saveBtn.disabled = true;
            }
        }

        // Fetch & Re-render AJAX Engine
        function fetchAndRenderAll() {
            const doctorId = window.DoctorSchedulePage.doctorId;
            
            Promise.all([
                fetch(`/DoctorSchedules/GetSchedules?doctorId=${doctorId}`).then(r => r.json()),
                fetch(`/DoctorSchedules/GetExceptions?doctorId=${doctorId}`).then(r => r.json())
            ])
            .then(([schedules, exceptions]) => {
                currentSchedules = schedules;
                currentExceptions = exceptions;
                
                existingSchedules.length = 0;
                schedules.forEach(s => {
                    existingSchedules.push({
                        scheduleId: s.scheduleId,
                        dayOfWeek: s.dayOfWeek,
                        startTimeStr: s.startTime,
                        endTimeStr: s.endTime,
                        effectiveFromStr: s.effectiveFrom,
                        effectiveToStr: s.effectiveTo,
                        isActive: s.isActive
                    });
                });

                renderSchedulesTable(schedules);
                renderSchedulesBoard(schedules);
                renderExceptions(exceptions);
            })
            .catch(err => {
                console.error("Error fetching schedule configuration details:", err);
            });
        }

        function renderSchedulesTable(schedules) {
            const tbody = document.querySelector('#schedule-table-view tbody');
            tbody.innerHTML = '';
            
            if (schedules.length === 0) {
                tbody.innerHTML = `
                    <tr>
                        <td colspan="7" class="text-center py-4 text-muted">
                            No schedules configured. Click "Add Schedule" to create one.
                        </td>
                    </tr>`;
                return;
            }
            
            const sorted = [...schedules].sort((a, b) => {
                if (a.dayOfWeek !== b.dayOfWeek) return a.dayOfWeek - b.dayOfWeek;
                return a.startTime.localeCompare(b.startTime);
            });
            
            sorted.forEach(s => {
                const tr = document.createElement('tr');
                const theme = getDayTheme(s.dayOfWeek);
                
                if (!s.isActive) {
                    tr.style = "opacity: 0.65; background-color: #fafafa;";
                }
                
                const effectiveToHtml = s.effectiveTo ? `<div class="text-secondary">To: ${formatDate(s.effectiveTo)}</div>` : '';
                const maxSessionHtml = s.maxPatientsPerSession ? `<div class="mt-1"><span class="badge bg-light text-muted border px-2 py-1.5"><i class="bi bi-shield-check me-1 text-info"></i>Max ${s.maxPatientsPerSession} / session</span></div>` : '';
                
                tr.innerHTML = `
                    <td class="fw-bold" style="border-left: 4px solid ${theme.color}; padding-left: 12px; color: ${theme.text};">${s.dayName}</td>
                    <td>
                        <span class="badge px-2 py-1.5" style="background-color: ${theme.bg}; border: 1px solid ${theme.border}; color: ${theme.text}; font-weight: 600; font-size: 0.825rem;">
                            ${formatTimeSpan(s.startTime)} - ${formatTimeSpan(s.endTime)}
                        </span>
                    </td>
                    <td>
                        <span class="badge bg-light text-dark border px-2 py-1.5"><i class="bi bi-hourglass-split me-1 text-primary"></i>${s.slotDurationMinutes} min</span>
                    </td>
                    <td>
                        <div><span class="badge bg-light text-dark border px-2 py-1.5"><i class="bi bi-people-fill me-1 text-success"></i>${s.maxPatientsPerSlot} / slot</span></div>
                        ${maxSessionHtml}
                    </td>
                    <td>
                        <small>
                            <div class="text-secondary">From: ${formatDate(s.effectiveFrom)}</div>
                            ${effectiveToHtml}
                        </small>
                    </td>
                    <td>
                        <div class="form-check form-switch mb-0">
                            <input class="form-check-input status-toggle-switch" type="checkbox" role="switch" id="statusSwitch-${s.scheduleId}" ${s.isActive ? 'checked' : ''} onchange="toggleScheduleStatus(${s.scheduleId}, this)">
                            <label class="form-check-label small text-muted ms-1" for="statusSwitch-${s.scheduleId}">${s.isActive ? 'Active' : 'Inactive'}</label>
                        </div>
                    </td>
                    <td class="text-end">
                        <button class="btn btn-sm btn-light border shadow-xs" title="Edit" onclick="editSchedule(${s.scheduleId}, ${s.dayOfWeek}, '${s.startTime}', '${s.endTime}', ${s.slotDurationMinutes}, ${s.maxPatientsPerSlot}, ${s.maxPatientsPerSession || 0}, '${formatDateISO(s.effectiveFrom)}', '${s.effectiveTo ? formatDateISO(s.effectiveTo) : ''}')">
                            <i class="bi bi-pencil text-primary"></i>
                        </button>
                        <button data-permission="MASTER.DOCTORS:CONFIGURE_SCHEDULER" class="btn btn-sm btn-light border text-danger shadow-xs" title="Delete" onclick="deleteSchedule(${s.scheduleId})">
                            <i class="bi bi-trash"></i>
                        </button>
                    </td>
                `;
                tbody.appendChild(tr);
            });
        }

        function renderSchedulesBoard(schedules) {
            const calendarView = document.getElementById('schedule-calendar-view');
            const colsContainer = calendarView.querySelector('.row');
            colsContainer.innerHTML = '';
            
            for (let d = 1; d <= 7; d++) {
                const theme = getDayTheme(d);
                const daySchedules = schedules.filter(s => s.dayOfWeek === d).sort((a, b) => a.startTime.localeCompare(b.startTime));
                
                const colDiv = document.createElement('div');
                colDiv.className = 'col';
                colDiv.style.minWidth = '105px';
                
                let cardsHtml = '';
                if (daySchedules.length > 0) {
                    daySchedules.forEach(s => {
                        const inactiveStyle = s.isActive ? "" : "opacity: 0.6; border-style: dashed !important; background-color: #f8fafc !important;";
                        const hour = parseInt(s.startTime.split(':')[0]);
                        const timeIcon = hour < 12 ? "bi-sun-fill text-warning" : (hour < 16 ? "bi-cloud-sun-fill text-info" : "bi-moon-stars-fill text-primary");
                        
                        cardsHtml += `
                            <div class="card border shadow-xs rounded p-2 text-start schedule-board-card transition-all" style="cursor: pointer; border-left: 4px solid ${theme.color} !important; border-color: ${theme.border}; background-color: #ffffff; ${inactiveStyle}" onclick="event.stopPropagation(); editSchedule(${s.scheduleId}, ${s.dayOfWeek}, '${s.startTime}', '${s.endTime}', ${s.slotDurationMinutes}, ${s.maxPatientsPerSlot}, ${s.maxPatientsPerSession || 0}, '${formatDateISO(s.effectiveFrom)}', '${s.effectiveTo ? formatDateISO(s.effectiveTo) : ''}')">
                                <div class="d-flex justify-content-between align-items-start">
                                    <span class="badge border px-1.5 py-0.5" style="font-size: 0.65rem; background-color: ${theme.bg}; color: ${theme.text}; border-color: ${theme.border} !important; font-weight: 600;">
                                        <i class="bi ${timeIcon} me-0.5"></i> ${formatTimeSpan(s.startTime)}
                                    </span>
                                    <div class="d-flex gap-1">
                                        <button type="button" class="btn btn-xs p-0 text-muted" onclick="event.stopPropagation(); editSchedule(${s.scheduleId}, ${s.dayOfWeek}, '${s.startTime}', '${s.endTime}', ${s.slotDurationMinutes}, ${s.maxPatientsPerSlot}, ${s.maxPatientsPerSession || 0}, '${formatDateISO(s.effectiveFrom)}', '${s.effectiveTo ? formatDateISO(s.effectiveTo) : ''}')">
                                            <i class="bi bi-pencil" style="font-size: 0.7rem;"></i>
                                        </button>
                                        <button data-permission="MASTER.DOCTORS:CONFIGURE_SCHEDULER" type="button" class="btn btn-xs p-0 text-danger" onclick="event.stopPropagation(); deleteSchedule(${s.scheduleId})">
                                            <i class="bi bi-trash" style="font-size: 0.7rem;"></i>
                                        </button>
                                    </div>
                                </div>
                                <div class="mt-1 fw-bold text-dark" style="font-size: 0.725rem;">to ${formatTimeSpan(s.endTime)}</div>
                                <div class="text-muted mt-1.5 d-flex flex-wrap gap-1" style="font-size: 0.65rem; line-height: 1.2;">
                                    <span class="badge bg-light text-dark border px-1 py-0.5" style="font-size: 0.62rem;"><i class="bi bi-hourglass-split me-0.5 text-primary"></i>${s.slotDurationMinutes} m</span>
                                    <span class="badge bg-light text-dark border px-1 py-0.5" style="font-size: 0.62rem;"><i class="bi bi-people-fill me-0.5 text-success"></i>Cap: ${s.maxPatientsPerSlot}</span>
                                </div>
                            </div>
                        `;
                    });
                } else {
                    cardsHtml = `
                        <div class="text-center text-muted my-auto py-3" style="font-size: 0.7rem;">
                            No slots
                        </div>
                    `;
                }
                
                colDiv.innerHTML = `
                    <div class="card h-100 border-0 shadow-sm day-column-card transition-all" style="min-height: 280px; border-top: 4px solid ${theme.color} !important; border-left: 1px solid ${theme.border} !important; border-right: 1px solid ${theme.border} !important; border-bottom: 1px solid ${theme.border} !important;" onclick="openScheduleModalForDay(${d})">
                        <div class="card-header py-2 text-center border-bottom fw-bold" style="background-color: ${theme.bg}; color: ${theme.text}; font-size: 0.85rem;">
                            ${theme.name}
                        </div>
                        <div class="card-body p-2 d-flex flex-column gap-2" style="background-color: #fafbfc;">
                            ${cardsHtml}
                        </div>
                    </div>
                `;
                colsContainer.appendChild(colDiv);
            }
        }

        function renderExceptions(exceptions) {
            const todayStr = formatDateISO(new Date());
            
            const activeToday = exceptions.filter(e => formatDateISO(e.exceptionDate) === todayStr);
            const upcomingExceptions = exceptions.filter(e => formatDateISO(e.exceptionDate) > todayStr).sort((a, b) => a.exceptionDate.localeCompare(b.exceptionDate));
            const pastExceptions = exceptions.filter(e => formatDateISO(e.exceptionDate) < todayStr).sort((a, b) => b.exceptionDate.localeCompare(a.exceptionDate));
            
            const todayTab = document.getElementById('today-tab');
            const upcomingTab = document.getElementById('upcoming-tab');
            const pastTab = document.getElementById('past-tab');
            
            todayTab.innerHTML = `Today (${activeToday.length}) ${activeToday.length > 0 ? '<span class="spinner-grow spinner-grow-sm text-danger ms-1" role="status" style="width: 8px; height: 8px; vertical-align: middle;"></span>' : ''}`;
            upcomingTab.innerHTML = `Upcoming (${upcomingExceptions.length})`;
            pastTab.innerHTML = `Past (${pastExceptions.length})`;
            
            const todayPaneUl = document.querySelector('#today-pane ul');
            todayPaneUl.innerHTML = '';
            if (activeToday.length > 0) {
                activeToday.forEach(e => {
                    const li = document.createElement('li');
                    li.className = 'list-group-item d-flex justify-content-between align-items-center py-3 bg-light-warning border-0 border-bottom';
                    li.innerHTML = `
                        <div>
                            <div class="fw-bold text-danger"><i class="bi bi-exclamation-triangle-fill me-1"></i> Today, ${formatDate(e.exceptionDate)}</div>
                            <div class="small text-dark mt-1">
                                <span class="badge bg-danger me-1">${e.exceptionType}</span>
                                ${e.reason || ''}
                            </div>
                        </div>
                        <button data-permission="MASTER.DOCTORS:CONFIGURE_SCHEDULER" class="btn btn-sm btn-light text-danger border" onclick="deleteException(${e.exceptionId})">
                            <i class="bi bi-x-lg"></i>
                        </button>
                    `;
                    todayPaneUl.appendChild(li);
                });
            } else {
                todayPaneUl.innerHTML = '<li class="list-group-item text-center py-4 text-muted small">No exceptions active today.</li>';
            }
            
            const upcomingPaneUl = document.querySelector('#upcoming-pane ul');
            upcomingPaneUl.innerHTML = '';
            if (upcomingExceptions.length > 0) {
                upcomingExceptions.forEach(e => {
                    const li = document.createElement('li');
                    li.className = 'list-group-item d-flex justify-content-between align-items-center py-3 border-0 border-bottom';
                    li.innerHTML = `
                        <div>
                            <div class="fw-bold text-dark">${formatDate(e.exceptionDate)}</div>
                            <div class="small text-muted mt-1">
                                <span class="badge bg-warning text-dark me-1">${e.exceptionType}</span>
                                ${e.reason || ''}
                            </div>
                        </div>
                        <button data-permission="MASTER.DOCTORS:CONFIGURE_SCHEDULER" class="btn btn-sm btn-light text-danger border" onclick="deleteException(${e.exceptionId})">
                            <i class="bi bi-x-lg"></i>
                        </button>
                    `;
                    upcomingPaneUl.appendChild(li);
                });
            } else {
                upcomingPaneUl.innerHTML = '<li class="list-group-item text-center py-4 text-muted small">No upcoming exceptions.</li>';
            }
            
            const pastPaneUl = document.querySelector('#past-pane ul');
            pastPaneUl.innerHTML = '';
            if (pastExceptions.length > 0) {
                pastExceptions.forEach(e => {
                    const li = document.createElement('li');
                    li.className = 'list-group-item d-flex justify-content-between align-items-center py-2 text-muted border-0 border-bottom';
                    li.innerHTML = `
                        <div class="small">
                            <div class="fw-semibold">${formatDate(e.exceptionDate)}</div>
                            <div>${e.exceptionType} - ${e.reason || ''}</div>
                        </div>
                        <button data-permission="MASTER.DOCTORS:CONFIGURE_SCHEDULER" class="btn btn-sm btn-link text-danger p-1 text-decoration-none" onclick="deleteException(${e.exceptionId})">
                            <i class="bi bi-x-lg"></i>
                        </button>
                    `;
                    pastPaneUl.appendChild(li);
                });
            } else {
                pastPaneUl.innerHTML = '<li class="list-group-item text-center py-4 text-muted small">No past exceptions.</li>';
            }
        }

        function toggleScheduleStatus(scheduleId, switchEl) {
            const label = document.querySelector(`label[for="${switchEl.id}"]`);
            if (!switchEl.checked) {
                Swal.fire({
                    title: 'Deactivate Schedule?',
                    text: "Deactivating will prevent future patient bookings. Existing bookings won't be deleted.",
                    icon: 'warning',
                    showCancelButton: true,
                    confirmButtonColor: '#d33',
                    cancelButtonColor: '#3085d6',
                    confirmButtonText: 'Yes, deactivate!'
                }).then((result) => {
                    if (result.isConfirmed) {
                        fetch(`/DoctorSchedules/DeleteSchedule/${scheduleId}`, { method: 'POST' })
                        .then(r => r.json())
                        .then(res => {
                            if (res.success) {
                                label.innerText = "Inactive";
                                Swal.fire({
                                    icon: 'success',
                                    title: 'Deactivated',
                                    text: res.message || 'Schedule deactivated.',
                                    timer: 1200,
                                    showConfirmButton: false
                                }).then(() => {
                                    fetchAndRenderAll();
                                });
                            } else {
                                switchEl.checked = true; 
                                Swal.fire('Error', res.message, 'error');
                            }
                        });
                    } else {
                        switchEl.checked = true; 
                    }
                });
            }
        }

        function openScheduleModal() {
            document.getElementById('scheduleForm').reset();
            document.getElementById('ScheduleId').value = 0;
            Array.from(document.getElementById('DayOfWeek').options).forEach(opt => opt.selected = false);
            updateDaySelectorUI();
            checkScheduleOverlaps();
            document.getElementById('scheduleModalLabel').innerText = 'Add Schedule';
            scheduleModal.show();
        }

        function openScheduleModalForDay(dayOfWeek) {
            document.getElementById('scheduleForm').reset();
            document.getElementById('ScheduleId').value = 0;
            Array.from(document.getElementById('DayOfWeek').options).forEach(opt => {
                opt.selected = (parseInt(opt.value) === parseInt(dayOfWeek));
            });
            updateDaySelectorUI();
            checkScheduleOverlaps();
            document.getElementById('scheduleModalLabel').innerText = 'Add Schedule';
            scheduleModal.show();
        }

        function editSchedule(id, day, start, end, duration, maxSlot, maxSession, effFrom, effTo) {
            document.getElementById('ScheduleId').value = id;
            Array.from(document.getElementById('DayOfWeek').options).forEach(opt => opt.selected = false);
            let optToSelect = document.getElementById('DayOfWeek').querySelector(`option[value="${day}"]`);
            if (optToSelect) optToSelect.selected = true;
            
            updateDaySelectorUI();

            document.getElementById('StartTime').value = start;
            document.getElementById('EndTime').value = end;
            document.getElementById('SlotDurationMinutes').value = duration;
            document.getElementById('MaxPatientsPerSlot').value = maxSlot;
            document.getElementById('MaxPatientsPerSession').value = maxSession == 0 ? '' : maxSession;
            document.getElementById('EffectiveFrom').value = effFrom;
            document.getElementById('EffectiveTo').value = effTo;
            
            checkScheduleOverlaps();

            document.getElementById('scheduleModalLabel').innerText = 'Edit Schedule';
            scheduleModal.show();
        }

        function saveSchedule() {
            const data = {
                ScheduleId: parseInt(document.getElementById('ScheduleId').value),
                DoctorId: parseInt(document.getElementById('DoctorId').value),
                DaysOfWeek: Array.from(document.getElementById('DayOfWeek').selectedOptions).map(opt => parseInt(opt.value)),
                StartTime: document.getElementById('StartTime').value,
                EndTime: document.getElementById('EndTime').value,
                SlotDurationMinutes: parseInt(document.getElementById('SlotDurationMinutes').value),
                MaxPatientsPerSlot: parseInt(document.getElementById('MaxPatientsPerSlot').value),
                MaxPatientsPerSession: document.getElementById('MaxPatientsPerSession').value ? parseInt(document.getElementById('MaxPatientsPerSession').value) : null,
                EffectiveFrom: document.getElementById('EffectiveFrom').value,
                EffectiveTo: document.getElementById('EffectiveTo').value ? document.getElementById('EffectiveTo').value : null,
                ScheduleType: "OPD"
            };

            if (data.DaysOfWeek.length === 0) {
                Swal.fire('Validation Error', 'Please select at least one day of the week.', 'warning');
                return;
            }

            fetch('/DoctorSchedules/SaveSchedule', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(data)
            })
            .then(r => r.json())
            .then(res => {
                if (res.success) {
                    scheduleModal.hide();
                    Swal.fire({
                        icon: 'success',
                        title: 'Success',
                        text: res.message,
                        timer: 1500,
                        showConfirmButton: false
                    }).then(() => {
                        fetchAndRenderAll();
                    });
                } else {
                    Swal.fire({
                        icon: 'error',
                        title: 'Error',
                        text: res.message
                    });
                }
            })
            .catch(err => {
                console.error(err);
                Swal.fire('Error', 'An unexpected error occurred.', 'error');
            });
        }

        function deleteSchedule(id) {
            Swal.fire({
                title: 'Are you sure?',
                text: "This will not delete past appointments.",
                icon: 'warning',
                showCancelButton: true,
                confirmButtonColor: '#d33',
                cancelButtonColor: '#3085d6',
                confirmButtonText: 'Yes, delete it!'
            }).then((result) => {
                if (result.isConfirmed) {
                    fetch(`/DoctorSchedules/DeleteSchedule/${id}`, { method: 'POST' })
                    .then(r => r.json())
                    .then(res => {
                        if (res.success) {
                            Swal.fire({
                                icon: 'success',
                                title: 'Deleted',
                                text: res.message || 'Schedule deleted.',
                                timer: 1200,
                                showConfirmButton: false
                            }).then(() => {
                                fetchAndRenderAll();
                            });
                        } else {
                            Swal.fire('Error', res.message, 'error');
                        }
                    });
                }
            });
        }

        function openExceptionModal() {
            document.getElementById('exceptionForm').reset();
            exceptionModal.show();
        }

        function saveException() {
            const fromDate = document.getElementById('excDateFrom').value;
            const toDate = document.getElementById('excDateTo').value;

            if (!fromDate) {
                Swal.fire('Error', 'From Date is required.', 'error');
                return;
            }

            const data = {
                DoctorId: parseInt(document.getElementById('ExceptionDoctorId').value),
                ExceptionDateFrom: fromDate,
                ExceptionDateTo: toDate ? toDate : fromDate,
                ExceptionType: document.getElementById('ExceptionType').value,
                Reason: document.getElementById('ExceptionReason').value
            };

            fetch('/DoctorSchedules/SaveException', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify(data)
            })
            .then(r => r.json())
            .then(res => {
                if (res.success) {
                    exceptionModal.hide();
                    Swal.fire({
                        icon: 'success',
                        title: 'Success',
                        text: res.message,
                        timer: 1500,
                        showConfirmButton: false
                    }).then(() => {
                        fetchAndRenderAll();
                    });
                } else {
                    Swal.fire({
                        icon: 'error',
                        title: 'Error',
                        text: res.message
                    });
                }
            })
            .catch(err => {
                console.error(err);
                Swal.fire('Error', 'An unexpected error occurred.', 'error');
            });
        }

        function deleteException(id) {
            Swal.fire({
                title: 'Are you sure?',
                text: "Do you want to delete this exception?",
                icon: 'warning',
                showCancelButton: true,
                confirmButtonColor: '#d33',
                cancelButtonColor: '#3085d6',
                confirmButtonText: 'Yes, delete it!'
            }).then((result) => {
                if (result.isConfirmed) {
                    fetch(`/DoctorSchedules/DeleteException/${id}`, { method: 'POST' })
                    .then(r => r.json())
                    .then(res => {
                        if (res.success) {
                            Swal.fire({
                                icon: 'success',
                                title: 'Deleted',
                                text: res.message || 'Exception deleted.',
                                timer: 1200,
                                showConfirmButton: false
                            }).then(() => {
                                fetchAndRenderAll();
                            });
                        } else {
                            Swal.fire('Error', res.message, 'error');
                        }
                    });
                }
            });
        }

        function toggleDarkMode() {
            const container = document.getElementById('config-page-container');
            if (!container) return;
            
            const isDark = container.classList.toggle('dark-mode');
            document.body.classList.toggle('dark-mode', isDark);
            
            // Toggle modal styles
            const sModal = document.getElementById('scheduleModal');
            const eModal = document.getElementById('exceptionModal');
            if (sModal) sModal.classList.toggle('dark-mode-modal', isDark);
            if (eModal) eModal.classList.toggle('dark-mode-modal', isDark);
            
            // Save preference
            localStorage.setItem('theme', isDark ? 'dark' : 'light');
            
            // Update button UI
            const icon = document.getElementById('darkModeIcon');
            const text = document.getElementById('darkModeText');
            if (isDark) {
                icon.className = 'bi bi-sun-fill text-warning';
                text.innerText = 'Light Mode';
            } else {
                icon.className = 'bi bi-moon-stars-fill text-primary';
                text.innerText = 'Dark Mode';
            }
            
            // Re-render dynamically to refresh color theme backgrounds
            if (currentSchedules) {
                renderSchedulesTable(currentSchedules);
                renderSchedulesBoard(currentSchedules);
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
                        const sModal = document.getElementById('scheduleModal');
                        const eModal = document.getElementById('exceptionModal');
                        if (sModal) sModal.classList.add('dark-mode-modal');
                        if (eModal) eModal.classList.add('dark-mode-modal');
                        
                        const icon = document.getElementById('darkModeIcon');
                        const text = document.getElementById('darkModeText');
                        if (icon) icon.className = 'bi bi-sun-fill text-warning';
                        if (text) text.innerText = 'Light Mode';
                    }
                });
            }
        })();

        // Initialize lists on DOM content loaded
        document.addEventListener('DOMContentLoaded', () => {
            fetchAndRenderAll();
        });
    
