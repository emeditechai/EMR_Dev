"""OPD and LAB patient flow chart. One source for three outputs - run: python3 Docs/PatientFlow/build_flowchart.py
  EMR.Web/PatientFlow/charts.html       the tabs and charts of Help Center > Patient Flow Chart
  EMR.Web/PatientFlow/patient-flow.pdf  its Export PDF (A3, made with Google Chrome), copied here for sending
  index.html (here)                     the stand-alone page
The chart styles are EMR.Web/wwwroot/css/patient-flow.css.
Rows are laid out top to bottom; a chart is a list of rows, each row is a list of nodes placed in named columns."""
import base64, os, re, shutil, subprocess, tempfile
from html import escape as esc

HERE = os.path.dirname(os.path.abspath(__file__))
WEB = os.path.join(HERE, '..', '..', 'EMR.Web')
CSS = re.sub(r'/\* font:start.*?font:end \*/', '', open(os.path.join(WEB, 'wwwroot/css/patient-flow.css')).read(), flags=re.S)
LOGO = base64.b64encode(open(os.path.join(HERE, 'logo.png'), 'rb').read()).decode()
CW = 6.9          # average width of a 14px character
def wrap(s, w, f=1.0):
    out, line = [], ''
    for word in s.split():
        t = (line + ' ' + word).strip()
        if line and len(t) * CW * f > w: out.append(line); line = word
        else: line = t
    return out + ([line] if line else [])

# the pages of the application: code -> (menu path, page title, address) - as in PageMaster / MenuMaster
LOB = 'LAB › LAB Order Booking / Registration'
PAGES = dict(
 reg=('OPD', 'Patient Registration', '/OPD/PatientRegistration'), svc=('OPD', 'Service Booking', '/OPD/ServiceBooking'), ros=('OPD', 'Doctor Roster', '/DoctorRoster/Index'),
 opd=('OPD', 'OPD Dashboard', '/OPD/Dashboard'), tok=('OPD', 'Token Management', '/OPD/TokenManagement'), vit=('OPD', 'Patient Vitals', '/Vitals/Index'),
 doc=('OPD', 'Doctor Dashboard', '/OPD/DoctorDashboard'), ocan=('OPD', 'Bill Cancellation & Refund', '/BillCancellation/Index'), oday=('OPD', 'OPD Day Closing', '/OpdDayClosing/Index'),
 over=('OPD', 'OPD Day Closing Verification', '/OpdDayClosing/Verify'),
 b2c=(LOB, 'B2C Booking / Registration', '/LabOrderBooking/B2CBooking'), b2cl=(LOB, 'B2C Order List', '/LabOrderBooking/B2COrderList'),
 b2b=(LOB, 'B2B Lab Billing & Booking', '/LabOrderBooking/B2BBooking'), b2bi=(LOB, 'B2B Invoices', '/LabOrderBooking/B2BInvoices'),
 b2bs=(LOB, 'B2B Multi-Bill Settlement', '/LabOrderBooking/B2BSettlement'), hd=('LAB', 'Home Collection Dispatch', '/LabHomeDispatch/Index'),
 bca=('LAB', 'Bill Change Approval', '/LabBillChangeApproval/Index'), ph=('LAB', 'Phlebotomist Phones', '/LabPhleboDevices/Index'),
 sc=('LAB', 'Sample Collection Management', '/SampleCollection/Index'), st=('LAB', 'Sample Transfer', '/SampleTransfer/Index'),
 rep=('LAB', 'Lab Reporting Entry', '/LabReporting/Index'), img=('LAB', 'Image Report Entry', '/LabImageReporting/Index'), mic=('LAB', 'Microbiology Report Entry', '/MicrobiologyReporting/Index'),
 pat=('LAB', 'Report Approval Dashboard', '/PathologistDashboard/Index'), un=('LAB', 'Un-Authorize Report', '/LabUnapprove/Index'), dis=('LAB', 'Lab Report Dispatch', '/LabReportDispatch/Index'),
 lcan=('LAB', 'Bill Cancellation & Refund', '/BillCancellation/Index'), out=('Reports › LAB', 'Outsourced Test Register', '/Reports/LabOutsourcedTests'),
 man=('OPD', 'OPD Manual Prescription Upload', '/OpdManualRx/Index'), cert=('OPD', 'Certificates', '/Certificates/Index'),
 est=('LAB', 'B2C Bill Estimate', '/LabEstimate/Index'), mod=('LAB', 'Modify Lab Bill', '/LabModifyBill/Index'), ws=('LAB', 'Work Sheet', '/LabWorksheet/Index'),
 ext=('LAB', 'External Document Upload', '/LabExternalDocuments/Index'), pcash=('LAB', 'Phlebotomist Cash Deposit', '/LabPhleboCash/Index'),
 pvr=('LAB', 'Phlebotomist Visit Report', '/LabPhleboVisitReport/Index'),
 lday=('LAB', 'LAB Day Closing', '/LabDayClosing/Index'), lver=('LAB', 'LAB Day Closing Verification', '/LabDayClosing/Verify'),
 app=('Utility', 'Approval Dashboard', '/ApprovalDashboard/Index'))
NO_LINK = {'ocan', 'lcan'}      # opened from the menu only: the page needs its module (OPD / LAB)
LINKS = []                      # (from chart, through, to chart), read from the arrows into the dark boxes
USED = {}                       # page code -> what it is used for (the page list)

class N:
    """kind: start end step ask msg ref check. t = title, s = second line (or list for check)"""
    def __init__(s, id, col, kind, t, sub='', w=None, link=None, pg=(), app='', multi=''): s.pg, s.app, s.multi = pg.split() if pg else [], app, multi.split(); s.id, s.col, s.kind, s.t, s.sub, s.w, s.link = id, col, kind, t, sub, w, link
    def size(s, colw):
        s.w = s.w or colw; s.ph = 38 * len(s.pg) + (38 if s.app else 0) + (17 * len(s.multi) + 7 if s.multi else 0)
        for c in s.pg + s.multi: USED.setdefault(c, []).append(s.t)
        if s.kind == 'ask':
            s.w = min(s.w, 250); s.tl = wrap(s.t, s.w * .56, 1.05); s.sl = []; s.h = 84 + 18 * max(0, len(s.tl) - 1)
        elif s.kind == 'check':
            s.tl = wrap(s.t, s.w - 32, 1.05); s.sl = []
            for item in s.sub:
                for i, l in enumerate(wrap(item, s.w - 50, .87)): s.sl.append((i == 0, l))
            s.h = 20 + 19 * len(s.tl) + 18 * len(s.sl) + 2 + s.ph
        else:
            s.tl = wrap(s.t, s.w - 34, 1.08); s.sl = wrap(s.sub, s.w - 30, .9) if s.sub else []
            s.h = 26 + 19 * len(s.tl) + 17 * len(s.sl)
            s.h = max(s.h - (6 if s.ph else 0), 40 if s.ph else 48) + s.ph
    def svg(s, app):
        x, y, w, h = s.x - s.w / 2, s.y, s.w, s.h
        o = []
        if s.kind == 'ask':
            o.append(f'<path class="ask" d="M{s.x} {y}L{x+w} {y+h/2}L{s.x} {y+h}L{x} {y+h/2}Z"/>')
        else:
            r = h / 2 if s.kind in ('start', 'end') else 6
            o.append(f'<rect class="{s.kind}" x="{x}" y="{y}" width="{w}" height="{h}" rx="{min(r,30)}"/>')
        if s.kind == 'check':
            ty = y + 24
            for l in s.tl: o.append(f'<text class="ct" x="{x+16}" y="{ty}">{esc(l)}</text>'); ty += 19
            for first, l in s.sl:
                if first: o.append(f'<path class="tick" d="M{x+16} {ty-5}l3.5 4l6 -8"/>')
                o.append(f'<text class="cs" x="{x+33}" y="{ty}">{esc(l)}</text>'); ty += 18
        else:
            n = 19 * len(s.tl) + 17 * len(s.sl); ty = y + (h - s.ph - n) / 2 + 14.5
            for l in s.tl: o.append(f'<text class="t {s.kind}t" x="{s.x}" y="{ty}">{esc(l)}</text>'); ty += 19
            for l in s.sl: o.append(f'<text class="s {s.kind}t" x="{s.x}" y="{ty-1}">{esc(l)}</text>'); ty += 17
        # the page strip: what to open for this step
        sy = y + h - s.ph
        if s.ph:
            i = 0 if s.kind == 'check' else .8
            o.append(f'<path class="strip" d="M{x+i} {sy}H{x+w-i}V{y+h-6}q0 {6-i} {i-6} {6-i}H{x+6}q{i-6} 0 {i-6} {i-6}Z"/>')
        for name, url, link in [(f'{PAGES[c][0].split(" › ")[0]} › ' + ('… › ' if PAGES[c][0] == LOB or ' › ' in PAGES[c][0] else '') + PAGES[c][1], PAGES[c][2], c not in NO_LINK) for c in s.pg] + ([(app, s.app, False)] if s.app else []):
            t = f'<text class="pn" x="{s.x}" y="{sy+16}">{esc(name)}</text><text class="pu" x="{s.x}" y="{sy+31}">{esc(url)}</text>'
            o.append(f'<g class="pg" data-url="{url}">{t}</g>' if link else t); sy += 38
        for c in s.multi:
            o.append(f'<g class="pg" data-url="{PAGES[c][2]}"><text class="pn" x="{s.x}" y="{sy+16}">LAB › {esc(PAGES[c][1])}</text></g>'); sy += 17
        g = ''.join(o)
        return f'<a href="#{s.link}">{g}</a>' if s.link else f'<g>{g}</g>'
    def p(s, side):
        return {'T': (s.x, s.y), 'B': (s.x, s.y + s.h), 'L': (s.x - s.w/2, s.y + s.h/2), 'R': (s.x + s.w/2, s.y + s.h/2)}[side]

CUT = {}         # chart -> where its paper copy is cut in two (see CUT_AT)
CUT_AT = dict(opd=('tok', 'v?', 'after the token', 'The patient waits, sees the doctor and gets the prescription.'),       # between these two boxes, heading, line
              phlebo=('con', 'ch', 'bill to punch out', 'Change the bill if needed, collect the payment and the samples, then close the day.'),
              patient=('rd', 'msg', 'after the report is sent', 'The patient downloads the report, finds old records and books the next visit or test.'))
def chart(cid, W, cols, rows, edges, label, gap=34, app='Phlebotomist App'):
    """edges: (from, to, label, opts) ; opts: s1,s2 sides; x = gutter x for loops; m = 0..1 position of the crossing"""
    nodes, y = {}, 10
    for row in rows:
        for n in row: n.x, cw = cols[n.col]; n.size(cw); nodes[n.id] = n
        h = max(n.h for n in row)
        for n in row: n.y = y + (h - n.h) / 2
        y += h + gap
    H = y - gap + 12
    if cid in CUT_AT:   # halfway to the top of the next row, its tallest box
        a, b = (nodes[i] for i in CUT_AT[cid][:2]); CUT[cid] = (a.y + a.h + min(n.y for n in next(r for r in rows if b in r))) / 2 + 4
    el, tx = [], []
    LINKS.extend(({'book': 'booking'}.get(cid, cid), n.t, n.sub, n.link) for n in nodes.values() if n.link and any(e[1] == n.id for e in edges))
    for n in nodes.values():     # a check hangs on the node of its row it names as its first edge
        pass
    for e in edges:
        a, b = nodes[e[0]], nodes[e[1]]; lab = e[2] if len(e) > 2 else ''; o = e[3] if len(e) > 3 else {}
        dash = 'check' in (a.kind, b.kind) and not o.get('solid')
        same = abs((a.y + a.h/2) - (b.y + b.h/2)) < 1
        if 's1' in o: s1, s2 = o['s1'], o['s2']
        elif same: s1, s2 = ('R', 'L') if a.x < b.x else ('L', 'R')
        else: s1, s2 = 'B', 'T'
        (x1, y1), (x2, y2) = a.p(s1), b.p(s2)
        x1 += o.get('dx1', 0); x2 += o.get('dx2', 0)
        y2 += o.get('dy2', 0)
        if 'x' in o: pts = [(x1, y1), (o['x'], y1), (o['x'], y2), (x2, y2)]
        elif s1 in 'LR' and s2 in 'LR': pts = [(x1, y1), (x2, y2)] if abs(y1-y2) < 1 else [(x1, y1), ((x1+x2)/2, y1), ((x1+x2)/2, y2), (x2, y2)]
        elif s1 in 'LR': pts = [(x1, y1), (x2, y1), (x2, y2)]
        elif s2 in 'LR': pts = [(x1, y1), (x1, y2), (x2, y2)]
        elif abs(x1 - x2) < 1: pts = [(x1, y1), (x2, y2)]
        else:
            my = y2 - gap/2 if not o.get('early') else y1 + gap/2
            pts = [(x1, y1), (x1, my), (x2, my), (x2, y2)]
        d = 'M' + 'L'.join(f'{px:g} {py:g}' for px, py in pts)
        el.append(f'<path class="{"dash" if dash else "wire"}" d="{d}"' + ('' if dash else f' marker-end="url(#{cid}-a)"') + '/>')
        if lab:
            (ax, ay), (bx, by) = pts[0], pts[1]
            if abs(ay - by) < 1:
                sg = 1 if bx > ax else -1; tx.append(f'<text class="lb" x="{ax+sg*8}" y="{ay-7}" style="text-anchor:{"start" if sg>0 else "end"}">{esc(lab)}</text>')
            else: tx.append(f'<text class="lb" x="{ax+9}" y="{ay+18 if by>ay else ay-10}" style="text-anchor:start">{esc(lab)}</text>')
    return (f'<svg viewBox="0 0 {W} {H:g}" style="--w:{W}px" role="img" aria-label="{esc(label)}"><defs><marker id="{cid}-a" viewBox="0 0 10 10" refX="9" refY="5" '
            f'markerWidth="8" markerHeight="8" orient="auto-start-reverse"><path class="head" d="M0 0L10 5L0 10z"/></marker></defs>'
            + ''.join(el) + ''.join(n.svg(app) for n in nodes.values()) + ''.join(tx) + '</svg>')

A3 = {'a': (165, 270), 'b': (545, 290), 'c': (985, 400)}      # side step / main line / checks

opd = chart('opd', 1200, A3, [
 [N('s','b','start','Patient arrives, calls or returns for follow-up')],
 [N('new','a','step','Register the patient','Details, photo and ID; Patient ID is created',pg='reg'), N('reg','b','ask','Already registered?'),
  N('c1','c','check','Registration checks',['One main ("Self") patient per phone; family may share it','Age: up to 150 years, 12 months, 30 days','ABHA number has 14 digits','ID file is PDF, JPG or PNG'])],
 [N('slot','b','step','Choose doctor, date and slot','Slots come from the doctor roster',pg='svc'),
  N('c2','c','check','Booking checks',['Slot has not passed and still has room','Doctor is not suspended','Previous day is closed, if the branch requires it'],pg='ros')],
 [N('svc','b','step','Add consultation and services','Fees fill in from the masters',pg='svc'),
  N('c3','c','check','Service checks',['At least one service on the bill','Registration charge added when validity has expired, if the branch charges it'])],
 [N('disc','a','step','Enter discount','Reason and approver',pg='svc'), N('d?','b','ask','Discount given?'),
  N('c4','c','check','Discount checks',['User has permission to give a discount','Reason and approver are both filled in'])],
 [N('bill','b','step','Save the OPD bill','Bill number created; booking message sent',pg='svc'),
  N('c5','c','check','Duplicate check',['One bill per booking: a retry reuses the same bill number'])],
 [N('due','a','step','Bill stays due','Balance collected from the OPD Dashboard',pg='opd'), N('paid','b','ask','Paid in full?'),
  N('c6','c','check','Payment checks',['Amount is not more than the balance','Bill is re-read, so two counters cannot collect the same due'])],
 [N('tok','b','step','Token is issued','One daily series for each branch',pg='tok'), N('pa','c','ref','Patient app','Patient sees the bill and the token there',w=330,link='patient')],
 [N('vid','a','msg','Video room created','Link sent; patient goes straight to the doctor queue'), N('v?','b','ask','Video consultation?')],
 [N('call','b','step','Patient waits, then is called in','Token board and waiting-room display',pg='tok')],
 [N('vit','b','step','Vitals recorded','BP, pulse, temperature, weight, SpO2',pg='vit')],
 [N('skip','a','step','Doctor skips the patient','Patient moves to the end of the queue',pg='doc'), N('here','b','ask','Patient present?'),
  N('c7','c','check','Access check',['A doctor opens only the patients in their own queue'])],
 [N('emr','b','step','Consultation in Doctor EMR','Complaints, diagnosis, medicines, tests, referral, follow-up',pg='doc'),
  N('c8','c','check','Consultation checks',['Follow-up date is after today and within one year','Referral names a speciality and an active doctor in it','A doctor cannot refer to themselves'])],
 [N('lab','a','ref','LAB booking','Advised tests are offered on the bill',link='booking'), N('t?','b','ask','Lab tests advised?')],
 [N('done','b','step','Doctor marks the visit completed',pg='doc')],
 [N('man','a','step','Upload the paper prescription','Medicines and lab tests can be listed too',pg='man'), N('pp','b','ask','Written on paper?'),
  N('c9','c','check','Upload checks',['Only after the visit is completed','PDF, JPG or PNG, up to 10 MB each'])],
 [N('rx','b','msg','Prescription printed or sent','Email and WhatsApp, if switched on'), N('cert','c','step','Certificate, if the patient asks','Fitness, sick leave, vaccination and others',w=330,pg='cert')],
 [N('e','b','end','OPD visit complete'), N('mc','c','ref','Money and day closing','OPD payments of the day are closed',w=330,link='money')],
], [('s','reg'),('reg','new','No'),('reg','c1'),('reg','slot','Yes'),('new','slot','',{'s1':'B','s2':'L'}),('slot','c2'),('slot','svc'),('svc','c3'),('svc','d?'),
 ('d?','disc','Yes'),('d?','c4'),('d?','bill','No'),('disc','bill','',{'s1':'B','s2':'L'}),('bill','c5'),('bill','paid'),('paid','due','No'),('paid','c6'),('paid','tok','Yes'),
 ('due','tok','Once paid',{'s1':'B','s2':'L'}),('tok','pa'),('tok','v?'),('v?','vid','Yes'),('v?','call','No'),('call','vit'),('vit','here'),('here','skip','No'),('here','c7'),('here','emr','Yes'),
 ('vid','emr','',{'s1':'L','s2':'L','x':14}),('skip','call','',{'s1':'T','s2':'L'}),
 ('emr','c8'),('emr','t?'),('t?','lab','Yes'),('t?','done','No'),('lab','done','',{'s1':'B','s2':'L'}),('done','pp'),('pp','man','Yes'),('pp','c9'),('pp','rx','No'),('man','rx','',{'s1':'B','s2':'L'}),('rx','cert'),('rx','e'),('e','mc','End of day')], 'OPD flow from arrival to completed visit', gap=28)

def halves(svg, cid):
    H = float(re.search(r'viewBox="0 0 \d+ ([\d.]+)"', svg)[1]); y = CUT[cid]
    def part(a, b): return svg.replace(f'{cid}-a', f'{cid}-p{a:g}').replace(f'viewBox="0 0 1200 {H:g}"', f'viewBox="0 {a:g} 1200 {b-a:g}"', 1)
    return part(0, y), part(y, H)
B4 = {'l': (155, 290), 'p': (480, 260), 'm': (640, 260), 'q': (800, 260), 'r': (1125, 290)}
book = chart('book', 1280, B4, [
 [N('opd','l','ref','From OPD','Tests advised by the doctor',link='opd'), N('s','m','start','Test request received'),
  N('est','r','step','Price estimate, if asked','No bill, payment or sample is made',pg='est')],
 [N('who','m','ask','Who pays the bill?')],
 [N('k1','l','check','Patient checks',['Age or date of birth is valid','One main patient per phone','Suspended referral doctor is refused']),
  N('p1','p','step','Find or register the patient','Search by phone or ID',pg='b2c'), N('q1','q','step','Choose the partner','Franchise or corporate company',pg='b2b'),
  N('k2','r','check','Partner checks',['Partner is selected','Corporate contract is in date','Beneficiary ID for government schemes'])],
 [N('k3','l','check','Test checks',['At least one test','Every test has a price','Test is on the branch rate list']),
  N('p2','p','step','Add tests or packages','B2C rate list; doctor-advised tests offered',pg='b2c'), N('q2','q','step','Add patient and tests','Prices from the partner rate list',pg='b2b'),
  N('k4','r','check','Patient and test checks',['Age or date of birth is valid','At least one test, each with a price'])],
 [N('k5','l','check','Appointment checks',['Date and time are not in the past','Home visit has address, state and country']),
  N('p3','p','step','Set collection type and time','At the lab, or home collection',pg='b2c'), N('q3','q','step','Set collection type and time','Partner collects, at the lab, or at home',pg='b2b'),
  N('k6','r','check','Appointment checks',['Date and time are not in the past','Home address is given for a home visit'])],
 [N('k7','l','check','Discount checks',['Permission, reason and approver','Points need the OTP sent to the card holder']),
  N('p4','p','step','Discount or membership points','Only when they apply',pg='b2c'), N('q4','q','step','Charge the partner','Postpaid credit, prepaid wallet or spot payment',pg='b2b'),
  N('k8','r','check','Account checks',['Bill fits within the credit limit','Wallet balance covers the bill','Franchise login pays from wallet only'])],
 [N('k9','l','check','Billing checks',['Previous day closed, if required','One bill per booking, even on retry','Amount is not more than the balance']),
  N('p5','p','step','Save bill and collect payment','Bill printed, or sent by email and WhatsApp',pg='b2c'), N('q5','q','step','Save the B2B bill','Invoice and settlement follow later',pg='b2b'),
  N('k10','r','check','Billing check',['Previous day closed, if required'])],
 [N('due','l','step','Balance stays due','Collected later; report is held until then',pg='b2cl'), N('pd','p','ask','Paid in full?'),
  N('q6','q','msg','Notify the patient','Only if the franchise allows it')],
 [N('p6','p','step','Token issued','Own daily series for LAB'), N('mb','r','ref','Money and day closing','Partner invoice and settlement',link='money')],
 [N('ct','m','ask','Where is the sample taken?')],
 [N('home','p','ref','Home collection','Phlebotomist App',link='home'), N('desk','q','ref','Sample collection','At the lab or centre',link='sample')],
], [('opd','s'),('est','s'),('s','who'),('who','p1','Patient (B2C)',{'s1':'L','s2':'T'}),('who','q1','Partner (B2B)',{'s1':'R','s2':'T'}),
 ('p1','k1'),('q1','k2'),('p1','p2'),('q1','q2'),('p2','k3'),('q2','k4'),('p2','p3'),('q2','q3'),('p3','k5'),('q3','k6'),('p3','p4'),('q3','q4'),('p4','k7'),('q4','k8'),
 ('p4','p5'),('q4','q5'),('p5','k9'),('q5','k10'),('p5','pd'),('q5','q6'),('q6','mb','If unpaid',{'s1':'R','s2':'T'}),('pd','due','No'),('pd','p6','Yes'),('due','ct','',{'s1':'B','s2':'L'}),
 ('p6','ct','',{'dx2':0}),('q6','ct'),('ct','home','Home',{'s1':'B','s2':'T','dx1':0}),('ct','desk','Lab',{'s1':'R','s2':'T'})], 'LAB booking for B2C and B2B')

home = chart('home', 1200, A3, [
 [N('s','b','start','Home collection booked')],
 [N('dis','a','step','Office assigns the visit','Choose who goes and when',pg='hd'), N('as','b','ask','Phlebotomist assigned?'),
  N('pd','c','ref',"Phlebotomist's day",'Every step in the app, from login to punch out',w=360,link='phlebo')],
 [N('in','b','step','Punch in on the Phlebotomist App','GPS and duty photos',app='Tap Punch In'),
  N('c1','c','check','Duty checks',['Phone is approved; shift and zone are set','More than 200 m from the branch is flagged for review','More than 15 minutes late is marked late'],pg='ph')],
 [N('go','b','step','Start journey','Visit shows as On the Way',app='Tap Start Journey'),
  N('c2','c','check','Journey checks',['Not before the booked date','Only one visit open at a time'])],
 [N('re','b','step','Mark reached','Arrival time and location saved',app='Tap Reached'),
  N('c3','c','check','Location check',['More than 200 m from the address needs a reason'])],
 [N('no','a','step','Visit cannot be done today','Office reassigns, sets a new time or closes',pg='hd'), N('av','b','ask','Patient available?')],
 [N('ver','b','step','Verify patient and take consent','Then begin collection',app='Check code, then Begin Collection'),
  N('c4','c','check','Identity checks',['4-digit WhatsApp code, or ID photo with a reason','Wrong code five times: a new code is needed','Photo of the signed consent'])],
 [N('req','a','step','Send bill change request','Add or remove a test, or ask for a discount',app='Tap Bill Change Request'), N('ch','b','ask','Bill change needed?'),
  N('c5','c','check','Approval check',['Samples cannot be saved while a request is waiting for the office','Test changes apply at once if approval is switched off'],pg='bca')],
 [N('pay','b','step','Collect payment at the door','Cash, UPI or card, with receipt number',app='Tap Record Payment'),
  N('c6','c','check','Payment checks',['Amount is not more than the balance','UPI and card need a reference number','Any amount left due needs a reason','Partner (B2B) bills take no payment'])],
 [N('nt','a','step','Tube not collected','New visit is created for the next day'), N('sc','b','step','Collect samples and scan each tube','Collection time is saved',app='Tap Collect Samples'),
  N('c7','c','check','Barcode checks',['Every tube is scanned, or marked with a reason','Barcode is not used on another booking','Pre-printed barcode was issued to this phlebotomist'])],
 [N('mh','a','ref','Money and day closing','Cash taken at the door goes to the counter',link='money'), N('ho','b','step','Hand over to the lab','Manifest number is created',app='Tap Hand Over Samples'),
  N('c8','c','check','Handover checks',["Receiver's name is entered",'Only collected visits can be handed over','Punch out needs every visit closed and every sample handed over'])],
 [N('e','b','ref','Sample collection','Lab continues with the samples',link='sample')],
], [('s','as'),('as','dis','No'),('as','in','Yes'),('as','pd','In detail'),('dis','in','',{'s1':'B','s2':'L'}),('in','c1'),('in','go'),('go','c2'),('go','re'),('re','c3'),('re','av'),('av','no','No'),('no','dis','',{'s1':'L','s2':'L','x':12}),
 ('av','ver','Yes'),('ver','c4'),('ver','ch'),('ch','req','Yes'),('ch','c5'),('ch','pay','No'),('req','pay','',{'s1':'B','s2':'L'}),('pay','c6'),('pay','sc'),('sc','nt'),('sc','c7'),('sc','ho'),('ho','mh','If cash'),('ho','c8'),('ho','e')],
 'Home collection with the Phlebotomist App')

# the phlebotomist's own day: button names as in the Phlebotomist App, rules as in usp_Phlebo_* (Docs/Home Collection User Manual.docx)
phlebo = chart('phlebo', 1200, A3, [
 [N('s','b','start','Phlebotomist starts the day')],
 [N('log','b','step','Log in to the Phlebotomist App','Choose the branch, if asked',app='Username and password, then Log In'),
  N('c1','c','check','Login checks',['User is set as a phlebotomist, with a shift and zone','First phone is approved by itself; another phone waits for the office'],pg='ph')],
 [N('in','b','step','Fill the duty checklist, punch in','Location is recorded only while on duty',app='Tap Punch In'),
  N('c2','c','check','Duty checks',['Photos: selfie, vehicle, medical bag, temperature gun','Own temperature is entered and GPS is on','More than 200 m from the branch is flagged for review','One punch in a day; over 15 minutes late is marked late'])],
 [N('job','b','step','Open the next visit','Patient, time, address, tests, balance',app='My Jobs › Pending')],
 [N('go','b','step','Travel to the patient','Navigate shows the way on the map',app='Tap Start Journey'),
  N('c3','c','check','Journey checks',['Not before the booked date','Only one visit open at a time'])],
 [N('re','b','step','Arrive at the address','After this, the office cannot change it',app='Tap Reached'),
  N('c4','c','check','Location check',['More than 200 m from the address needs a reason'])],
 [N('no','a','step','Leave it, take the next visit','Skipped or not available: Visit Again later today. Reschedule: the office sets a new time',app='Skip, Not Available or Reschedule'), N('av','b','ask','Can the sample be taken now?'),
  N('c5','c','check','Reason checks',['Not available and reschedule need a reason','A skipped visit can be given its reason at day end'])],
 [N('ver','b','step','Verify the patient','4-digit code on the patient\'s WhatsApp',app='Send code, then Check code'),
  N('c6','c','check','Identity checks',['No code: photo of the ID proof, with a reason','Wrong code five times: a new code is needed'])],
 [N('con','b','step','Take the consent photo','And the prescription, if there is one',app='Consent photo, then Begin Collection'),
  N('c7','c','check','Consent check',['Collection begins only after verification and consent'])],
 [N('req','a','step','Send a bill change request','Test, discount, payment mode or patient details',app='Tap Bill Change Request'), N('ch','b','ask','Bill change needed?'),
  N('c8','c','check','Bill change checks',['Samples cannot be saved while a request is waiting','If approval is switched off, test changes apply at once','A partner (B2B) bill cannot be changed here'],pg='bca')],
 [N('pay','b','step','Collect the payment','Cash, UPI or card, with receipt number',app='Tap Record Payment'),
  N('c9','c','check','Payment checks',['Amount is not more than the balance','UPI and card need a reference number','Any amount left due needs a reason','Partner (B2B) bills take no payment'])],
 [N('nt','a','step','Tube not taken','Choose why; a new visit is made for the next day',app='Mark as not collected'), N('sc','b','step','Collect samples and scan each tube','Tests in the same tube share one barcode',app='Collect Samples › Save Sample Collected'),
  N('c10','c','check','Barcode checks',['Every collected tube is scanned','Barcode is not used on another booking','Pre-printed barcode was issued to this phlebotomist'])],
 [N('mo','b','ask','More visits today?')],
 [N('lab','a','ref','Sample collection','Samples handed over by the phlebotomist',link='sample'), N('ho','b','step','Hand over the samples at the lab','Enter the receiver and box temperature',app='Hand Over Samples › Submit Manifest'),
  N('c11','c','check','Handover checks',["Receiver's name is entered",'Only collected visits can be handed over'])],
 [N('cl','a','step','Close your day','Skipped: give a reason, it goes to the office. Not available: cancel the visit, the bill stays',app='Close: Not Visited, or Cancel Visit'), N('sk','b','ask','Skipped or not available left?')],
 [N('out','b','step','Punch out','Kilometres for the day are worked out',app='Tap Punch Out'),
  N('c12','c','check','Punch-out checks',['No visit is still open','Every collected sample is handed over','Every skipped or not-available visit is closed'])],
 [N('of','a','ref','Home collection','Not visited: the office plans the visit again',link='home'), N('e','b','end','Day finished'), N('mn','c','ref','Money and day closing','Cash held is deposited at the counter',w=330,link='money')],
], [('s','log'),('log','c1'),('log','in'),('in','c2'),('in','job'),('job','go'),('go','c3'),('go','re'),('re','c4'),('re','av'),('av','no','No'),('av','c5'),('no','job','',{'s1':'T','s2':'L'}),('av','ver','Yes'),
 ('ver','c6'),('ver','con'),('con','c7'),('con','ch'),('ch','req','Yes'),('ch','c8'),('ch','pay','No'),('req','pay','',{'s1':'B','s2':'L'}),('pay','c9'),('pay','sc'),('sc','nt'),('sc','c10'),('sc','mo'),
 ('mo','job','Yes',{'s1':'L','s2':'L','x':12}),('mo','ho','No'),('ho','lab'),('ho','c11'),('ho','sk'),('sk','cl','Yes'),('sk','out','No'),('cl','out','',{'s1':'B','s2':'L'}),('cl','of','',{'s1':'B','s2':'T'}),('out','c12'),('out','e'),('e','mn','If cash')],
 "The phlebotomist's day in the app, from login to punch out", gap=30)

sample = chart('sample', 1200, A3, [
 [N('h','a','ref','From home collection','Handed over by the phlebotomist',link='home'), N('s','b','start','Patient or sample reaches the lab')],
 [N('o','b','step','Open the bill, print barcode labels','One barcode per tube',pg='sc'),
  N('c1','c','check','Before collection',['Home samples open here only after handover','Franchise pre-printed barcode is validated','A franchise sees only its own orders'])],
 [N('co','b','step','Mark the sample collected','One test, a profile or all together',pg='sc'),
  N('c2','c','check','Collection check',['Collection time is not before the booking time'])],
 [N('rj','a','step','Reject or re-collect','Reason is recorded',pg='sc'), N('ok','b','ask','Sample suitable?')],
 [N('out','a','step','Outside laboratory','Sent and received dates are tracked',pg='out'), N('w','b','ask','Where is it tested?')],
 [N('here','b','step','Sample ready for testing'), N('tr','c','step','Transfer to another branch','That branch receives the samples',w=290,pg='st')],
 [N('e','b','ref','Report entry','Appears in the reporting work list',link='report'),
  N('c3','c','check','Transfer checks',['Only collected samples can be sent','Sending and receiving branch must differ','Tests with no sample, such as radiology, are not sent'])],
], [('h','o','',{'s1':'B','s2':'L'}),('s','o'),('o','c1'),('o','co'),('co','c2'),('co','ok'),('ok','rj','No'),('rj','co','New sample',{'s1':'T','s2':'L'}),('ok','w','Yes'),
 ('w','out','Outsourced'),('w','tr','Other branch',{'s1':'R','s2':'T'}),('w','here','This branch'),('tr','here','After receipt'),('here','e'),('tr','c3','',{'s1':'B','s2':'T'})], 'Sample collection, rejection and transfer')

R3 = {'a': (200, 330), 'b': (600, 330), 'c': (1000, 330)}
report = chart('report', 1200, R3, [
 [N('ws','a','step','Print the bench work sheet','Optional: numeric tests, to write values by hand',pg='ws'), N('s','b','start','Collected sample in the work list'), N('k4','c','check','Access checks',['Technician or pathologist login only','Test is in the user\'s department','Lab serial number, if the branch uses it'])],
 [N('ty','b','ask','Which report type?')],
 [N('n1','a','step','Lab report (numeric)','Values, with H / L / critical flag and previous result',pg='rep'), N('n2','b','step','Descriptive report','Template with formatted text, such as imaging',pg='img'), N('n3','c','step','Microbiology report','Culture and parameter results, narrative text',pg='mic')],
 [N('k1','a','check','Entry checks',['Reference range is set for the patient','Listed answers are chosen from the list','At least one result is entered']),
  N('k2','b','check','Entry checks',['At least one test report is entered','User has rights to this screen']),
  N('k3','c','check','Entry checks',['Listed answers are chosen from the list','Narrative text is not blank','Reference range is set for numeric values'])],
 [N('sub','b','step','Submit','The technician sends it for validation',multi='rep img mic')],
 [N('fix','a','step','Correct or re-collect','Re-collect goes back to sample collection'), N('r?','b','ask','Result acceptable?')],
 [N('val','b','step','Validate','A senior confirms the result',multi='rep img mic'), N('k5','c','check','Validation checks',['User has validate permission','No failed quality control on the test'])],
 [N('crit','a','step','Record critical communication','Who, how and when; asked on the page you approve from'), N('cr','b','ask','Critical or panic value?')],
 [N('path','a','step','Report Approval Dashboard','Pathologists sign level by level',pg='pat'), N('pa','b','ask','Pathologist approval required?')],
 [N('ap','b','step','Approve','Here, or by the last sign-off level',multi='rep img mic'), N('k6','c','check','Approval checks',['Approve permission, or own sign-off level','Critical communication is recorded','No failed quality control on the test'])],
 [N('un','a','step','Un-authorise, if an error is found','Reason needed: re-test or re-collect',pg='un'), N('e','b','ref','Report dispatch','Report is final when every test is approved',link='dispatch')],
], [('s','ty'),('s','ws','If used'),('ws','n1'),('ty','n1','Numeric',{'s1':'L','s2':'T'}),('ty','n2','Descriptive'),('ty','n3','Microbiology',{'s1':'R','s2':'T'}),('n1','k1','',{'solid':1}),('n2','k2','',{'solid':1}),('n3','k3','',{'solid':1}),
 ('k1','sub','',{'s1':'B','s2':'L','solid':1}),('k2','sub','',{'solid':1}),('k3','sub','',{'s1':'B','s2':'R','solid':1}),('s','k4'),('sub','r?'),('r?','fix','No'),('fix','sub','',{'s1':'T','s2':'L','dy2':14}),('r?','val','Yes'),('val','k5'),('val','cr'),
 ('cr','crit','Yes'),('cr','pa','No'),('crit','pa','',{'s1':'B','s2':'T'}),('pa','path','Yes'),('pa','ap','No'),('path','ap','All levels signed',{'s1':'B','s2':'L'}),('ap','k6'),('ap','e'),('e','un'),('un','fix','',{'s1':'L','s2':'L','x':14})],
 'Report entry, submission, validation and approval')

dispatch = chart('dispatch', 1200, A3, [
 [N('s','b','start','Tests approved'), N('ext','c','step','Outside document attached','Only for tests marked for it; prints under the test',w=330,pg='ext')],
 [N('wt','a','step','Wait for the remaining tests','Approved tests can already be printed'), N('al','b','ask','Every test approved?')],
 [N('hold','a','step','Report waits for payment','Collect the balance, or settle the partner bill',pg='b2cl b2bs'), N('pd','b','ask','Bill fully paid?'),
  N('c1','c','check','Due checks',['B2B report can be printed before settlement, but is not sent','B2C report is printed with a due only if the branch allows it and an approver agrees to the reason'],pg='app')],
 [N('auto','b','msg','Report sent to the patient','PDF by email and WhatsApp, automatically'),
  N('c2','c','check','Notification checks',['Email or WhatsApp is switched on for the branch','Patient has a valid email or phone number','For a franchise bill, patient notification is allowed'])],
 [N('desk','b','step','Report Dispatch desk','Print, download or send again',pg='dis'),
  N('c3','c','check','Print checks',['Copies after the first are marked DUPLICATE','A corrected report is sent as Revised'])],
 [N('fu','a','ref','Follow-up in OPD','Patient returns to the doctor with the report',link='opd'), N('dr','b','ask','Doctor follow-up needed?')],
 [N('e','b','end','Report delivered'), N('pa','c','ref','Patient app','Patient opens the report on the phone',w=330,link='patient')],
], [('ext','s'),('s','al'),('al','wt','No'),('wt','s','',{'s1':'T','s2':'L'}),('al','pd','Yes'),('pd','hold','No'),('pd','c1'),('pd','auto','Yes'),('hold','auto','Once paid',{'s1':'B','s2':'L'}),('auto','c2'),('auto','desk'),('desk','c3'),('desk','dr'),
 ('dr','fu','Yes'),('dr','e','No'),('e','pa')], 'Report dispatch and patient notification')

M4 = {'a': (160, 280), 'b': (480, 280), 'm': (320, 600), 'c': (810, 280), 'd': (1130, 280)}
money = chart('money', 1280, M4, [
 [N('od','a','ref','From OPD','Bills, dues and refunds',link='opd'), N('lb','b','ref','From LAB booking','Bills, dues and refunds',link='booking'),
  N('hm','c','ref','From home collection','Cash taken at the door',link='home'), N('bb','d','ref','From LAB booking','Unpaid partner (B2B) bills',link='booking')],
 [N('oc','a','step','Cashier closes the OPD day','Counts the cash and hands it over',pg='oday'), N('lc','b','step','Cashier closes the LAB day','Counts the cash and hands it over',pg='lday'),
  N('cash','c','step','Deposit at the counter','Cash held by the phlebotomist goes down',pg='pcash'), N('inv','d','step','Invoice the partner','Unpaid and part-paid bills',pg='b2bi')],
 [N('kc','m','check','Closing checks',['A difference between counted and expected cash needs a remark','Cash goes to another person, or to the bank with a slip number','Cash taken after closing goes into a second closing of the day']),
  N('kp','c','check','Deposit checks',['Not more than the cash held','UPI and card go straight to the lab account']), N('set','d','step','Settle the partner payment','Only bills that are invoiced',pg='b2bs')],
 [N('ov','a','step','Verify the OPD closing',pg='over'), N('lv','b','step','Verify the LAB closing',pg='lver'),
  N('kv','c','check','Verification checks',['Manager or Finance user with the verify permission','Own closing only if the branch allows it']), N('rel','d','ref','Report dispatch','A settled bill releases the report',link='dispatch')],
 [N('q','m','ask','Cash correct?'), N('bk','c','step','Sent back with a reason','The cashier corrects it and submits again')],
 [N('e','m','end','Day closed',w=280), N('kn','c','check','Next day',['If the branch switches it on, payments are refused until earlier days are closed'])],
], [('od','oc'),('lb','lc'),('hm','cash'),('bb','inv'),('oc','kc','',{'solid':1}),('lc','kc','',{'solid':1}),('cash','kp','',{'s1':'B','s2':'T'}),('inv','set'),('set','rel'),
 ('kc','ov','',{'solid':1}),('kc','lv','',{'solid':1}),('lv','kv'),('ov','q'),('lv','q'),('q','bk','No'),('q','e','Yes'),('e','kn')], 'Payments, partner settlement and day closing')

# the patient's side: names as in the eCare360 Patient app (EMRPatientPortal), rules as in EMR.Api PatientAppController / PatientAuthController
patient = chart('patient', 1200, A3, [
 [N('o','a','ref','From OPD','OPD bill is saved',link='opd'), N('s','b','start','Patient has a bill'), N('l','c','ref','From LAB booking','Lab bill is saved',w=330,link='booking')],
 [N('bill','b','msg','Bill comes to the patient','PDF by WhatsApp and email'),
  N('c1','c','check','Message checks',['WhatsApp or email is switched on for the branch','Patient has a mobile number or email','For a franchise bill, patient notification is allowed'])],
 [N('ver','a','step','Verify the mobile number','Code comes on WhatsApp, then choose a password',app='New to the app? Verify your mobile number'), N('new','b','ask','First time in the app?'),
  N('c2','c','check','Sign-in checks',['Mobile number or email is in the patient record','The 6-digit code works for 10 minutes','Password has 8 or more characters, a letter and a digit','Five wrong passwords lock the sign-in for 10 minutes'])],
 [N('in','b','step','Sign in','Email or mobile number, and the password',app='Tap Sign in')],
 [N('fam','b','step','Choose whose records to see','Only the head of a family has this choice',app='Names above the bottom tabs'),
  N('c3','c','check','Family check',['Members are registered on the same mobile number'])],
 [N('see','b','step','Open the bill','Shows paid, part paid or unpaid',app='Home › Bills')],
 [N('vis','a','step','See the token and visit progress','Token shows once the bill is paid',app='Home › Appointments › the visit'), N('wh','b','ask','Which bill is it?')],
 [N('rx','a','step','Read the prescription','After the doctor has saved it',app='Home › Prescriptions'), N('pro','b','step','Follow the lab order','From booking and sample to approval and delivery',app='Home › Reports › the bill › Progress')],
 [N('wt','a','step','Wait, or pay the balance','Shows the tests approved so far, or Pay to view',app='Home › Reports › the bill'), N('rd','b','ask','Report ready?'),
  N('c4','c','check','Report checks',['Every test on the bill is approved','Bill is fully paid','For a franchise bill, patient notification is allowed; if not, the collection centre gives the report'])],
 [N('msg','b','msg','Report comes to the patient','PDF by email and WhatsApp, if switched on'), N('dsp','c','ref','From Dispatch','Lab sends the report by itself',w=330,link='dispatch')],
 [N('op','b','step','Download the report in the app','All tests together, or one test at a time',app='Home › Reports › Report'),
  N('c5','c','check','Download check',['The link is used within 10 minutes'])],
 [N('rec','b','step','Find old records any time','Reports, prescriptions, vitals, visits and bills',app='Records tab')],
 [N('bd','a','step','Book a doctor visit','Doctor, day and time; pay at the OPD counter',app='Doctors › Book visit'), N('mo','b','ask','Visit or test needed?'),
  N('bt','c','step','Book lab tests','Sample at home or at the lab; bill stays due',w=330,app='Lab Tests › View cart › Place order')],
 [N('ro','a','ref','OPD','Token is issued when the bill is paid',link='opd'), N('e','b','end','Patient has all records'), N('rl','c','ref','LAB booking','Order goes to home or lab collection',w=330,link='booking')],
], [('o','s'),('l','s'),('s','bill'),('bill','c1'),('bill','new'),('new','ver','Yes'),('new','c2'),('new','in','No'),('ver','fam','',{'s1':'B','s2':'L'}),('in','fam'),('fam','c3'),('fam','see'),('see','wh'),
 ('wh','vis','OPD'),('wh','pro','Lab'),('vis','rx'),('rx','rec','',{'s1':'L','s2':'L','x':12}),('pro','rd'),('rd','wt','No'),('rd','c4'),('rd','msg','Yes'),('wt','msg','',{'s1':'B','s2':'L'}),('dsp','msg'),
 ('msg','op'),('op','c5'),('op','rec'),('rec','mo'),('mo','bd','Visit'),('mo','bt','Test'),('mo','e','No'),('bd','ro'),('bt','rl')],
 'What the patient does in the app after billing and after the report is sent', gap=30, app='Patient App')

# ── the overview: two lines, joined twice ──
def overview():
    X = [100 + i * 173 for i in range(7)]
    o = ['<svg class="map" viewBox="0 0 1240 470" style="--w:1240px" role="img" aria-label="OPD line and LAB line, joined where the doctor advises tests and where the report returns for follow-up">']
    def line(y, c, items, x0=0):
        o.append(f'<path class="rail {c}" d="M{X[x0]} {y}H{X[x0+len(items)-1]}"/>')
        for i, (t, s) in enumerate(items):
            x = X[x0 + i]
            o.append(f'<circle class="stop {c}" cx="{x}" cy="{y}" r="15"/>')
            up = y < 200
            o.append(f'<text class="mt" x="{x}" y="{y-50 if up else y+44}">{t}</text><text class="ms" x="{x}" y="{y-30 if up else y+64}">{s}</text>')
    o.append(f'<path class="join" d="M{X[4]} 120V205Q{X[4]} 225 {X[4]-20} 225H{X[0]+20}Q{X[0]} 225 {X[0]} 245V330"/>')
    o.append(f'<path class="join back" d="M{X[6]} 330V145"/>')
    line(120, 'o', [('Register','Patient ID'),('Book and pay','Doctor, slot, bill'),('Token','Issued on payment'),('Vitals','Before the doctor'),('Doctor EMR','Consultation'),('Prescription','Print or send'),('Follow-up','Visit with the report')])
    line(330, 'l', [('Lab booking','B2C or B2B'),('Collection','Lab or home'),('Report entry','Three report types'),('Submit','Technician'),('Validate','Senior'),('Approve','Pathologist'),('Dispatch','Print, email, WhatsApp')])
    o.append(f'<text class="jl" x="{X[2]}" y="213">Doctor advises lab tests</text><text class="jl" x="{X[6]-12}" y="230" style="text-anchor:end">Report goes with the</text><text class="jl" x="{X[6]-12}" y="248" style="text-anchor:end">patient to follow-up</text>')
    o.append('<text class="nm o" x="85" y="30">OPD</text><text class="nm l" x="85" y="452">LAB</text></svg>')
    return ''.join(o)

SEC = [
 ('opd','o','OPD: from arrival to prescription', 'A token is issued only when the bill is paid in full, so the doctor queue holds confirmed patients.', opd,
  ['Bill cancelled: full or part refund, with a reason, from Bill Cancellation.','End of day: the cashier submits the day closing and a supervisor verifies it.']),
 ('booking','l','LAB booking: B2C and B2B', 'A walk-in patient pays at the counter. A franchise or company is billed on its own rates and account.', book,
  ['Part payment: a token can still be issued with a due if the branch setting allows it.','Tests cancelled: the amount is refunded and the tests leave the work lists.','Wrong referral doctor: correct it in LAB › Modify Lab Bill, until the doctor commission is calculated.','End of day: LAB payments are closed too, see Money and closing.','On the phone: the patient sees the bill and follows the order, see Patient app.']),
 ('home','l','Home collection with the Phlebotomist App', 'The office sees each visit from assignment to handover. Location, identity and barcode are checked on the way.', home,
  ['No signal: visit steps are saved on the phone and sent later. Payment, photos and samples need a signal.','App not used: if the branch switches the app off, home samples are collected on the lab screen.']),
 ('phlebo','l',"Phlebotomist's day in the app", 'Punch in, finish one visit at a time, hand over the samples, then punch out. The button to tap is under each step.', phlebo,
  ['Before the first day: the office switches on Is Phlebotomist in User Master, with the certification number, shift, zone and branch.','Forgot password: a code comes on WhatsApp, to the mobile number saved in User Master.',
   'No signal: visit steps are saved on the phone and sent later. Punching, photos, payment and samples need a signal.','Afterwards: LAB › Phlebotomist Visit Report shows every visit, with the reasons given in the app.']),
 ('sample','l','Sample collection and transfer', 'Only a collected, suitable sample reaches the reporting work list.', sample,
  ['Collection not tracked: if the branch switches it off, lab samples are marked collected at billing.']),
 ('report','l','Report entry to approval', 'Every report type passes the same three gates: submit, validate, approve.', report,
  ['Allergy tests have their own entry screen, with quality control and panel checks.','Every change is kept in the audit history, with the user and time.']),
 ('dispatch','l','Report dispatch and patient notification', 'The final report goes out by itself once every test is approved and the bill is paid.', dispatch,
  ['Report not sent: the dispatch desk can send it again and sees the result for each channel.']),
 ('money','l','Money and day closing', 'Counter payments, cash from home visits and partner bills, each to its close.', money,
  ['Each cashier closes their own receipts and refunds, once for OPD and once for LAB.','Petty cash: a float given out or returned is counted in the first closing of the day.']),
 ('patient','o','Patient app: after the bill and after the report', 'What the patient sees and does on the phone. Where to tap is under each step.', patient,
  ['Payment: the app shows what is due, but takes no payment. The patient pays at the counter, or at the door for a home visit.','No pop-up alerts: messages come by WhatsApp and email. In the app, pull down to refresh.',
   'Forgot password: a code comes on WhatsApp, to the mobile number in the patient record.','Wrong details: the reception corrects the patient record, and the app shows the change.']),
]
TABS = dict(opd='OPD', booking='LAB booking', home='Home collection', phlebo="Phlebotomist's day", sample='Sample collection', report='Report approval', dispatch='Dispatch', money='Money and closing', patient='Patient app', pages='Page list')
def note(x): return f"<li><b>{esc(x.split(':')[0])}:</b>{esc(x.split(':', 1)[1])}</li>" if ':' in x else f'<li>{esc(x)}</li>'
def section(i, c, t, p, svg, ex, attr=''):
    return (f'<section id="{attr and "pf-"}{i}" class="{c}"{attr}><header><h2>{esc(t)}</h2><p>{esc(p)}</p></header>'
            f'<div class="scroll" tabindex="0" aria-label="{esc(t)} chart">{svg}</div><ul class="ex">{"".join(map(note, ex))}</ul></section>')
def paper(x):    # the stand-alone page holds the whole chart for the screen, and its two halves for paper
    if x[0] not in CUT: return section(*x)
    a, b = halves(x[4], x[0])
    return section(*x[:4], f'<div class="scr">{x[4]}</div><div class="prt">{a}</div><div class="prt next"><header><h2>{esc(x[2].split(":")[0])}, continued: {CUT_AT[x[0]][2]}</h2><p>{CUT_AT[x[0]][3]}</p></header>{b}</div>', x[5])
body = '\n'.join(paper(x) for x in SEC)
BODY2 = lambda: body + pages()
# ── the page list ──
USED['ocan'] = ['Cancel an OPD bill and refund']; USED['lcan'] = ['Cancel a LAB bill or some tests, and refund']
USED['mod'] = ['Correct the referral doctor of a bill']; USED['pvr'] = ['See every home visit of a phlebotomist, with the reasons given in the app']
def plist():
    rows = ''.join(f'<tr><td><b>{esc(t)}</b></td><td>{esc(m)}</td><td>' + (f'<span class="pg" data-url="{u}">{u}</span>' if c not in NO_LINK else u)
                   + f'</td><td>{esc("; ".join(dict.fromkeys(USED[c])))}</td></tr>' for c, (m, t, u) in sorted(PAGES.items(), key=lambda x: ['OPD', 'LAB', 'Reports', 'Utility'].index(x[1][0].split(' › ')[0])))
    return f'<table><thead><tr><th>Page</th><th>Menu</th><th>Address</th><th>Used for</th></tr></thead><tbody>{rows}</tbody></table>'
assert not set(PAGES) - set(USED), set(PAGES) - set(USED)
LINKS += [('booking', '', 'LAB payments of the day are closed', 'money'), ('booking', '', 'Patient sees the bill and follows the order', 'patient')]      # in the chart's notes, not arrows
def connect():
    rows = ''.join(f'<tr><td><a href="#{a}"><b>{TABS[a]}</b></a></td><td>{esc(u)}</td><td><a href="#{b}"><b>{TABS[b]}</b></a></td></tr>' for a, t, u, b in sorted(LINKS, key=lambda x: list(TABS).index(x[0])))
    return f'<div class="con"><h3>How the charts connect</h3><table><thead><tr><th>From</th><th>Through</th><th>To</th></tr></thead><tbody>{rows}</tbody></table></div>'
def linked(h):   # in the application the pages open in a new tab
    h = re.sub(r'<g class="pg" data-url="([^"]+)">(.*?)</g>', r'<a class="pg" href="\1" target="_blank">\2</a>', h)
    return re.sub(r'<span class="pg" data-url="([^"]+)">(.*?)</span>', r'<a class="pg" href="\1" target="_blank">\2</a>', h)
def pages(attr=''):
    return (f'<section id="{attr and "pf-"}pages" class="o"{attr}><header><h2>Pages used in the flow</h2><p>Where to find each page in the menu, and its address after the site name.</p></header>'
            f'<div class="scroll" tabindex="0" aria-label="Page list">{plist()}</div>{connect() if not attr else ''}</section>')
def box(shape, text): return f'<span><svg viewBox="0 0 42 26" aria-hidden="true">{shape}</svg>{text}</span>'
def rect(c): return f'<rect class="{c}" x="1" y="2" width="40" height="22" rx="4"/>'
KEY = ('<div class="key">' + box(rect('step'), 'Step') + box('<path class="ask" d="M21 1L41 13L21 25L1 13Z"/>', 'Decision')
       + box(rect('check') + '<path class="tick" d="M15 13l4 5l8 -10"/>', 'Validation: the step stops, asks for a reason or is flagged if this is not met')
       + box(rect('step') + '<path class="strip" d="M1.8 14H40.2V20q0 3.2 -3.2 3.2H5q-3.2 0 -3.2 -3.2Z"/>', 'Page to open: menu and address') + box(rect('msg'), 'Message or link to the patient') + box(rect('ref'), 'Continues in another chart') + '</div>')

# ── the application page: tabs + one panel per chart ──
def tab(i, name): return f'<button type="button" role="tab" id="tab-{i}" data-chart="{i}" aria-controls="pf-{i}">{name}</button>'
charts = ('<div class="pf-tabs" role="tablist" aria-label="Charts">' + tab('overview', 'Overview') + ''.join(tab(i, n) for i, n in TABS.items()) + '</div>\n<div class="pf-body">\n'
          + f'<div id="pf-overview" role="tabpanel" aria-labelledby="tab-overview"><div class="scroll" tabindex="0" aria-label="Overview map">{overview()}</div>{connect()}</div>\n'
          + '\n'.join(section(*x, attr=f' role="tabpanel" aria-labelledby="tab-{x[0]}" hidden') for x in SEC) + pages(' role="tabpanel" aria-labelledby="tab-pages" hidden') + f'\n{KEY}</div>\n')
os.makedirs(os.path.join(WEB, 'PatientFlow'), exist_ok=True)
open(os.path.join(WEB, 'PatientFlow', 'charts.html'), 'w').write(linked(charts))

page = f'''<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>OPD and LAB patient flow</title>
<meta name="claude:search" content="Flow charts of an outpatient (OPD) and laboratory (LAB) software workflow, from patient booking to lab report dispatch. An overview map links to the detailed charts: OPD, B2C and B2B lab booking, home collection, the phlebotomist's day, sample collection, report approval, dispatch, money and the patient app. Each step shows its validations. Also known as a process map or swimlane diagram.">
<meta name="viewport" content="width=device-width,initial-scale=1">
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Figtree:wght@400;500;600;700&display=swap">
<style>
{CSS}
:root{{color-scheme:light dark}}:root[data-theme=light]{{color-scheme:light}}:root[data-theme=dark]{{color-scheme:dark}}
.pf{{--bg:light-dark(#fff,#17131d);--ink:light-dark(#221a2c,#f3eef8);--mut:light-dark(#5d5566,#b9b0c4);--line:light-dark(#6b6275,#a79db3);--o:light-dark(#6a17cf,#b98aff);--l:light-dark(#d1044a,#ff7ba3);
--ot:light-dark(#f3eafd,#2b1d42);--lt:light-dark(#fdeaf0,#3d1826);--card:light-dark(#fff,#211b29);--chk:light-dark(#f5f4f6,#272130);--on:light-dark(#fff,#17131d)}}
*{{box-sizing:border-box;min-width:0}}html{{scroll-padding-top:64px}}body{{margin:0;background:var(--bg);font-size:16px;line-height:1.5;overflow-x:clip}}
.top,section,nav,.pf .key{{padding-inline:max(16px,calc((100vw - 1240px)/2))}}section{{padding-block:clamp(32px,5vw,60px)}}
.top{{padding-block:28px 8px}}.logo{{background:#fff;border-radius:6px;display:inline-block;padding:4px}}.logo img{{display:block;width:210px;max-width:100%}}
h1{{font-size:clamp(32px,4.4vw,50px);line-height:1.05;margin:22px 0 10px;font-weight:700;letter-spacing:-.02em;text-wrap:balance}}.top>p{{max-width:66ch;margin:0 0 12px;color:var(--mut);font-size:17px}}
nav{{display:flex;gap:6px;overflow-x:auto;padding-block:8px;background:var(--bg);border-block:1px solid color-mix(in srgb,var(--line) 35%,transparent);z-index:2}}
nav a{{flex:none;color:var(--ink);text-decoration:none;font-weight:600;font-size:15px;padding:10px 14px;border-radius:6px}}nav a:hover{{background:var(--chk)}}.pf .key{{padding-block:18px}}
@media(min-width:900px){{nav{{position:sticky;top:0}}}}

.prt{{display:none}}
@media print{{.scr{{display:none}}.prt{{display:block}}.next{{break-before:page}}@page{{size:A3 portrait;margin:11mm}}@page land{{size:A3 landscape;margin:11mm}}.top,.pf .key,#sample,#dispatch,#money{{page:land}}.con{{break-inside:avoid;margin-top:18px}}
:root{{color-scheme:light!important}}*{{-webkit-print-color-adjust:exact;print-color-adjust:exact}}nav{{display:none}}.top,section,.pf .key{{padding-inline:0}}.top{{padding-top:0}}
section{{break-before:page;padding-block:0}}.pf section header{{margin-bottom:14px;padding:14px 20px}}.pf .scroll{{overflow:visible}}.pf .scroll svg{{min-width:0;max-width:100%;max-height:346mm}}
#sample svg,#dispatch svg,#money svg{{max-height:205mm!important}}.top .scroll{{margin-top:24px}}.pf table{{font-size:12.5px}}.pf th,.pf td{{padding-block:5px}}.pf .ex{{margin-top:14px}}}}
</style></head><body class="pf">
<div class="top"><span class="logo"><img src="data:image/png;base64,{LOGO}" alt="eMeditechPlus, Tech driven HealthCare"></span>
<h1>Patient flow from booking to lab report</h1><p>OPD and LAB run as two separate lines. They join when the doctor advises tests, and again when the report comes back for follow-up.</p>
<div class="scroll" tabindex="0" aria-label="Overview map">{overview()}</div></div>
<nav aria-label="Charts">{''.join(f'<a href="#{i}">{n}</a>' for i, n in TABS.items())}</nav>
{KEY}
{BODY2()}</body></html>'''
open(os.path.join(HERE, 'index.html'), 'w').write(page)

# ── the PDF, printed from the stand-alone page ──
CHROME = next((c for c in ('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', shutil.which('google-chrome'), shutil.which('chrome'),
                           r'C:\Program Files\Google\Chrome\Application\chrome.exe') if c and os.path.exists(c)), None)
if not CHROME: raise SystemExit('Google Chrome was not found: the pages are updated, the PDF is not.')
pdf = os.path.abspath(os.path.join(WEB, 'PatientFlow', 'patient-flow.pdf'))
with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as prof:
    subprocess.run([CHROME, '--headless', '--disable-gpu', f'--user-data-dir={prof}', '--virtual-time-budget=6000', '--no-pdf-header-footer',
                    f'--print-to-pdf={pdf}', 'file://' + os.path.join(HERE, 'index.html')], check=True, stderr=subprocess.DEVNULL)
shutil.copyfile(pdf, os.path.join(HERE, 'OPD and LAB Patient Flow.pdf'))
print('Written: charts.html, patient-flow.pdf, index.html')
