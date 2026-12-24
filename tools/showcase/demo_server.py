# Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.
"""The showcase's stand-in for the AfyaMkononi backend.

    python tools/showcase/demo_server.py            # http://127.0.0.1:8787
    curl -X POST http://127.0.0.1:8787/demo/reset   # back to the first scene

One invented clinic day, kept in memory and shared by the Patient, Doctor and
Peer Navigator showcase apps, so a booking made in one appears in the others.
It listens on this computer only (the emulator reaches it as 10.0.2.2), never
contacts the real service, and accepts any sign-in. Everyone and everything
in it is made up. It is for demonstrations, not for testing: the real rules
live in services/backend.
"""
import base64
import json
import os
import re
import sys
import threading
import time
import uuid
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlsplit

HERE = os.path.dirname(os.path.abspath(__file__))
KENYA = timezone(timedelta(hours=3))
LOCK = threading.RLock()
LOG = os.environ.get('SHOWCASE_LOG') == '1'
ACTIVE = ('CONFIRMED', 'WAITING', 'IN_CONSULTATION')


def now():
    return datetime.now(timezone.utc)


def iso(t):
    return t.astimezone(timezone.utc).strftime('%Y-%m-%dT%H:%M:%S.%fZ') if t else None


def when(text):
    return datetime.fromisoformat(text.replace('Z', '+00:00'))


def uid(name):
    return str(uuid.uuid5(uuid.NAMESPACE_URL, 'afya-showcase/' + name))


def mins(n):
    return timedelta(minutes=n)


def grid(t):
    """The next whole ten minutes."""
    t = t.replace(second=0, microsecond=0)
    return t + mins(10 - t.minute % 10)


def media(name):
    path = os.path.join(HERE, 'media', name)
    if not os.path.isfile(path):
        return None
    with open(path, 'rb') as f:
        return f.read()


class Refuse(Exception):
    def __init__(self, status, code, message):
        super().__init__(message)
        self.status, self.code, self.message = status, code, message


# ---------------------------------------------------------------------------
# Who is who. Amina, Dr. Grace and Joy (the peer) are the signed-in people.
# The peer's ids match apps/mobile/lib/dev/showcase_main.dart.
# ---------------------------------------------------------------------------
AMINA, GRACE, JOY = 'user-amina', 'user-grace', 'user-brian'
PEOPLE = {  # patient id: name, year of birth, sex, user
    'patient-amina': ('Amina Wanjiru', 2003, 'FEMALE', AMINA),
    'patient-peter': ('Peter Kamau', 2001, 'MALE', 'user-peter'),
    'patient-neema': ('Neema Kiptoo', 2004, 'FEMALE', 'user-neema'),
    'patient-samuel': ('Samuel Njoroge', 1999, 'MALE', 'user-samuel'),
    'patient-faith': ('Faith Achieng', 2002, 'FEMALE', 'user-faith'),
    'patient-kevin': ('Kevin Otieno', 2000, 'MALE', 'user-kevin'),
    'patient-joy': ('Joy Chebet', 2005, 'FEMALE', 'user-joy'),
}
DOCTORS = {  # doctor id: name, specialty, hospital, years, licence, on duty, user
    'doctor-grace': ('Grace Otieno', 'General Practice', 'Umoja Youth Clinic', 9, 'A12345', True, GRACE),
    'doctor-kevin': ('Kevin Mutiso', 'HIV Care', 'Lakeside Wellness Centre', 12, 'A20417', True, 'user-dr-kevin'),
    'doctor-sarah': ('Sarah Chebet', 'Sexual & Reproductive Health', 'Nyota Health Centre', 7, 'A18830', True, 'user-dr-sarah'),
    'doctor-daniel': ('Daniel Mwangi', 'Adolescent Health', 'Umoja Youth Clinic', 5, 'A31102', False, 'user-dr-daniel'),
    'doctor-fatma': ('Fatma Hassan', 'Mental Health', 'Pwani Community Hospital', 15, 'A09276', True, 'user-dr-fatma'),
}
PEERS = {
    'peer-brian': ('Joy Atieno', 'Nairobi', 'Umoja Youth Clinic', 'I listen first. Ask me anything.', JOY),
    'peer-otieno': ('Brian Ochieng', 'Kisumu', 'Lakeside Youth Network', 'Here to help you feel less alone.', 'user-peer-ochieng'),
    'peer-ali': ('Ali Bakari', 'Mombasa', 'Pwani Youth Centre', 'Happy to talk in English or Kiswahili.', 'user-peer-ali'),
}
REPLIES = [
    'Thank you, that is very clear.',
    'I understand. I will do that.',
    'Can I ask one more thing about this later?',
    'Okay, thank you for explaining.',
]


def peer_name(name):
    first, _, last = name.partition(' ')
    return f'{first} {last[:1]}.' if last else first


def age_range(year):
    age = now().year - year
    low = age // 5 * 5
    return f'{low}-{low + 4}'


class World:
    """Everything the apps can see, rebuilt by reset()."""

    def __init__(self):
        self.reset()

    # -- building the scene -------------------------------------------------
    def reset(self):
        self.started = now()
        self.n = 1100
        self.appointments, self.slots, self.messages, self.notes = [], [], {}, []
        self.reads, self.questions, self.articles, self.files = {}, [], [], {}
        self.requests, self.peer_slots, self.peer_messages, self.dependents = [], [], {}, []
        self.photos = {AMINA: media('amina.jpg'), GRACE: media('grace.jpg'), JOY: media('joy.jpg'),
                       'user-dr-kevin': media('kevin.jpg')}
        self.duty = True
        self.profile = {
            'id': 'patient-amina', 'user_id': AMINA, 'full_name': 'Amina Wanjiru', 'date_of_birth': '2003-03-14',
            'gender': 'FEMALE', 'blood_group': 'O+', 'weight_kg': 58, 'emergency_contact_phone': '+254700000112',
            'emergency_contact_relation': 'Sister', 'residential_address': 'Kilimani, Nairobi',
            'guardian_patient_id': None, 'relationship': None}
        self.peer_profile = {
            'id': 'peer-brian', 'full_name': 'Joy Atieno', 'county': 'Nairobi',
            'organization': 'Umoja Youth Clinic', 'bio': 'I listen first. Ask me anything.',
            'approval_status': 'APPROVED', 'approval_note': None}
        self.doctor_name = 'Dr. Grace Otieno'
        self.prefs = {'operational_enabled': True, 'engagement_enabled': True, 'quiet_hours_enabled': False,
                      'quiet_hours_start_local': '22:00', 'quiet_hours_end_local': '07:00',
                      'greeting_notifications_enabled': True, 'religious_greetings_enabled': False,
                      'preferred_language': 'en'}
        t = self.started

        # Dr. Grace's day. `rolling` visits stay ahead of the clock until
        # someone opens them, so the scene is always ready to show.
        a = self.visit('patient-amina', 'doctor-grace', 'VIDEO', grid(t), 'I would like to talk about PrEP',
                       'I travel for work and want to know how to keep taking it.', rolling=10)
        self.say(a, 'user-amina', 'Hello doctor, can I ask something before our call?', -16)
        self.say(a, GRACE, 'Of course, Amina. What would you like to know?', -14)
        self.say(a, 'user-amina', 'Can I start PrEP if I travel often?', -11)
        self.say(a, GRACE, 'Yes, you can. We will plan your refills around your travel. Let us talk it through today.', -7)
        self.attach(a, 'INTAKE', 'intake.jpg', 1)
        b = self.visit('patient-peter', 'doctor-grace', 'CHAT', grid(t) + mins(30), 'Questions after my HIV test',
                       'My result was negative. When should I test again?', rolling=40)
        self.say(b, 'user-peter', 'Hi doctor. My test last week was negative. When should I test again?', -22)
        self.visit('patient-neema', 'doctor-grace', 'VIDEO', grid(t) + mins(100), 'Headaches in the evening',
                   'For about a week, mostly after school.', rolling=110)
        self.visit('patient-samuel', 'doctor-grace', 'VIDEO', t - mins(130), 'Skin rash on my arm', 'It itches at night.',
                   done='', ended=t - mins(118))
        c = self.visit('patient-faith', 'doctor-grace', 'VIDEO', t - mins(200), 'Follow-up visit',
                       'The medicine helped.', done='COMPLETED_WITH_RX', ended=t - mins(190))
        self.attach(c, 'PRESCRIPTION', 'prescription.jpg', 1, 'Take after meals. Come back if it returns.')
        self.visit('patient-kevin', 'doctor-grace', 'VIDEO', t - mins(260), 'General health check', '', missed=t - mins(190))
        for days, who, kind, why, end in (
                (3, 'patient-joy', 'CHAT', 'Choosing a contraceptive', 'COMPLETED_NO_RX'),
                (9, 'patient-peter', 'VIDEO', 'HIV testing and next steps', 'COMPLETED_NO_RX'),
                (16, 'patient-neema', 'VIDEO', 'Headaches', 'COMPLETED_WITH_RX'),
                (24, 'patient-faith', 'VIDEO', 'First visit', 'COMPLETED_WITH_RX')):
            s = t - timedelta(days=days, minutes=40)
            v = self.visit(who, 'doctor-grace', kind, s, why, 'Told us in their own words before the visit.', done=end, ended=s + mins(10))
            if end == 'COMPLETED_WITH_RX':
                self.attach(v, 'PRESCRIPTION', 'prescription.jpg', 1, 'Take after meals.')

        # Amina's other visits.
        d = self.visit('patient-amina', 'doctor-sarah', 'CHAT', grid(t) + timedelta(days=1), 'Contraception options', '')
        self.say(d, 'user-dr-sarah', 'Hello Amina, I look forward to our chat tomorrow.', -90)
        e = self.visit('patient-amina', 'doctor-grace', 'VIDEO', t - timedelta(days=6, minutes=30), 'General health check',
                       'I would like advice on eating well.', done='COMPLETED_WITH_RX', ended=t - timedelta(days=6, minutes=20))
        self.attach(e, 'INTAKE', 'intake.jpg', 1)
        self.attach(e, 'PRESCRIPTION', 'prescription.jpg', 1, 'Drink plenty of water and rest.')
        self.visit('patient-amina', 'doctor-kevin', 'VIDEO', t - timedelta(days=21), 'HIV test counselling', '',
                   done='COMPLETED_NO_RX', ended=t - timedelta(days=21) + mins(10))

        # Peer support.
        r = self.request('patient-neema', 'peer-brian', 'CHAT', grid(t) + mins(10), 'Staying on track with my health goals', 'ACCEPTED')
        self.peer_say(r, 'user-neema', "Hi! Thanks for accepting. I'd like to talk about staying on track with my health goals.", -19)
        self.peer_say(r, JOY, "Hi Neema! I'm glad you reached out. What is working for you so far?", -15)
        self.peer_say(r, 'user-neema', 'Mornings are fine. I sometimes forget when I am away from home.', -6)
        self.request('patient-amina', 'peer-brian', 'CHAT', grid(t) + mins(50), 'Building a daily routine', 'PENDING')
        self.request('patient-peter', 'peer-brian', 'CALL', grid(t) + mins(130), 'Follow-up and motivation', 'PENDING')
        self.request('patient-kevin', 'peer-brian', 'CALL', t - timedelta(days=1), 'After a clinic visit', 'ACCEPTED', missed=True)

        by_doctor = {'answering_doctor': 'Dr. Grace Otieno', 'answering_doctor_verified': True, 'answering_doctor_specialty': 'General Practice'}
        for channel, author, asked in (('DOCTOR', by_doctor, (
                ('Is it safe to take PrEP every day?', 'PrEP', 70, None),
                ('How often should I get tested for HIV?', 'HIV Testing', 190, None),
                ('How do I tell my family about my status?', 'Stigma & Mental Health', 400, None),
                ('Can I use condoms and PrEP together?', 'PrEP', 1500, 'Yes, and it is a good idea. PrEP helps prevent HIV, and condoms also help prevent other infections and pregnancy.'),
                ('What does undetectable mean?', 'ART', 2900, 'It means treatment has lowered the amount of HIV in the blood so far that a test cannot find it. A person who keeps an undetectable level does not pass HIV on through sex. Keep taking treatment and going for your check-ups.'),
                ('Where can I get a free HIV test?', 'HIV Testing', 4300, 'Many public clinics and youth centres offer free, private testing. Open Facilities in this app to find one near you.'))),
                ('PEER', {'answering_peer': 'Joy Atieno'}, (
                ('How do you remember to take your medicine every day?', 'ART', 45, None),
                ('Who did you talk to first?', 'Stigma & Mental Health', 240, None),
                ('Is it normal to feel nervous before a test?', 'HIV Testing', 1700, 'Yes, many people do. I took a friend with me, and it helped to have someone there while I waited.'),
                ('What do I say to friends who ask too many questions?', 'Stigma & Mental Health', 3100, 'You choose what you share, and with whom. I say "I would rather not talk about that today". A good friend will respect it.')))):
            for text, cat, ago, reply in asked:
                q = self.ask(text, cat, channel, 'user-other', t - mins(ago))
                if reply:
                    q.update(author, status='ANSWERED', answer_text=reply, answered_at=iso(t - mins(ago - 60)))
        self.write_articles(t)

        for user, kind, title, body, entity, ref, ago, read in (
                (AMINA, 'CONSULTATION_REMINDER_15M', 'Consultation in 15 minutes', 'Your video consultation with Dr. Grace Otieno starts soon.', 'APPOINTMENT', a['id'], 4, False),
                (AMINA, 'PRESCRIPTION_AVAILABLE', 'Prescription ready', 'Your prescription is in Health Records.', 'APPOINTMENT', e['id'], 8600, True),
                (AMINA, 'BOOKING_CONFIRMED', 'Booking confirmed', 'Your chat consultation with Dr. Sarah Chebet is booked.', 'APPOINTMENT', d['id'], 95, True),
                (GRACE, 'CONSULTATION_REMINDER_15M', 'Consultation in 15 minutes', 'Amina Wanjiru, video consultation.', 'APPOINTMENT', a['id'], 4, False),
                (GRACE, 'BOOKING_CONFIRMED', 'New appointment', 'Neema Kiptoo booked a video consultation.', 'APPOINTMENT', a['id'], 55, True),
                (JOY, 'PEER_REQUEST_NEW', 'New support request', 'Amina W. has requested a support session with you.', 'PEER_REQUEST', self.requests[1]['id'], 6, False),
                (JOY, 'NEW_CHAT_MESSAGE', 'New message', 'You have a new message in your peer support chat.', 'PEER_CHAT', r['chat'], 6, False)):
            self.notify(user, kind, title, body, entity, ref, ago, read)
        self.refill()

    def visit(self, patient, doctor, modality, start, why, note, done=None, ended=None, missed=None, rolling=0):
        self.n += 1
        a = {'id': uid(f'visit/{self.n}'), 'number': f'AFY-{self.n}', 'patient': patient, 'doctor': doctor,
             'modality': modality, 'status': 'CONFIRMED', 'start': start, 'end': start + mins(10), 'why': why,
             'note': note, 'outcome': None, 'completed_at': None, 'missed_at': missed, 'documents': [],
             'rolling': rolling, 'patient_in': False, 'doctor_in': False}
        a['chat'] = uid('chat/' + a['id'])
        if done is not None:
            a.update(status='COMPLETED', outcome=done or None, completed_at=ended)
        self.appointments.append(a)
        self.messages[a['chat']] = []
        if doctor == 'doctor-grace' and start > now() - timedelta(days=1):
            self.slots.append({'id': uid('slot/' + a['id']), 'doctor': doctor, 'start': start, 'end': start + mins(10),
                               'status': 'BOOKED', 'appointment': a['id']})
        return a

    def attach(self, a, kind, name, page, note=None, data=None, mime='image/jpeg'):
        doc = {'id': uid(f"doc/{a['id']}/{kind}/{page}/{time.time_ns()}"), 'kind': kind, 'page': page, 'mime': mime,
               'at': a['completed_at'] or min(now(), a['start'] - mins(30)) if name else now(), 'note': note, 'corrections': []}
        self.files[doc['id']] = (data if data is not None else media(name) or b'', mime)
        a['documents'].append(doc)
        return doc

    def say(self, a, sender, text, ago=0, attachment=None):
        m = {'id': uid(f"m/{a['chat']}/{time.time_ns()}/{len(self.messages[a['chat']])}"), 'sender_id': sender,
             'content': text, 'at': now() + mins(ago), 'attachment': attachment}
        self.messages[a['chat']].append(m)
        return m

    def request(self, patient, peer, kind, start, topic, status, missed=False):
        self.n += 1
        r = {'id': uid(f'peer-request/{self.n}'), 'patient': patient, 'peer': peer, 'kind': kind, 'start': start,
             'end': start + mins(10), 'topic': topic, 'status': status, 'note': None, 'missed': missed, 'referred': None}
        r['chat'] = uid('peer-chat/' + r['id'])
        self.requests.append(r)
        self.peer_messages[r['chat']] = []
        if start > now():
            self.peer_slots.append({'id': uid('peer-slot/' + r['id']), 'peer': peer, 'start': start, 'end': start + mins(10),
                                    'status': 'BOOKED' if status == 'ACCEPTED' else 'REQUESTED', 'request': r['id']})
        return r

    def peer_say(self, r, sender, text, ago=0, **more):
        m = {'id': uid(f"pm/{r['chat']}/{time.time_ns()}/{len(self.peer_messages[r['chat']])}"), 'conversation_id': r['chat'],
             'sender_id': sender, 'content': text, 'at': now() + mins(ago), 'attachment': None, 'referral': None, **more}
        self.peer_messages[r['chat']].append(m)
        return m

    def ask(self, text, category, channel, user, when):
        x = {'id': uid(f'q/{len(self.questions)}/{text}'), 'question_text': text, 'category': category, 'channel': channel, 'created_at': iso(when),
             'user': user, 'status': 'OPEN', 'answer_text': None, 'answered_at': None, 'answering_doctor': None}
        self.questions.append(x)
        return x

    def notify(self, user, kind, title, body, entity, ref, ago=0, read=False):
        at = now() - mins(ago)
        self.notes.append({'id': uid(f'note/{time.time_ns()}/{len(self.notes)}'), 'user_id': user, 'notification_type': kind,
                           'title': title, 'body': body, 'related_entity_type': entity, 'related_entity_id': ref,
                           'delivery_status': 'DELIVERED', 'created_at': iso(at), 'read_at': iso(at) if read else None,
                           'metadata': {'appointment_id': ref} if entity == 'APPOINTMENT' else {}})

    # -- keeping the scene fresh -------------------------------------------
    def refill(self):
        """Visits nobody opened move ahead of the clock; open times never run out."""
        t = now()
        for a in self.appointments:
            if a['rolling'] and a['status'] == 'CONFIRMED' and not (a['patient_in'] or a['doctor_in']) and a['start'] < t - mins(4):
                a['start'] = grid(t) + mins(a['rolling'] - 10)
                a['end'] = a['start'] + mins(10)
                for s in self.slots:
                    if s['appointment'] == a['id']:
                        s.update(start=a['start'], end=a['end'])
        base = grid(t)
        for n, doctor in enumerate(DOCTORS):
            taken = {s['start'] for s in self.slots if s['doctor'] == doctor and s['status'] != 'CANCELLED'}
            coming = [s for s in self.slots if s['doctor'] == doctor and s['status'] == 'AVAILABLE' and s['start'] > t]
            if len(coming) >= 8:
                continue
            wanted = [base + mins(k + 10 * n) for k in (20, 40, 60, 70, 120, 150)]  # each doctor has their own free times
            for day in (1, 2):
                morning = (t.astimezone(KENYA) + timedelta(days=day)).replace(hour=9, minute=0, second=0, microsecond=0)
                wanted += [morning + mins(k) for k in (0, 10, 30, 60, 90, 330, 360)]
            for s in wanted:
                s = s.astimezone(timezone.utc)
                if s not in taken:
                    self.slots.append({'id': uid(f'slot/{doctor}/{iso(s)}'), 'doctor': doctor, 'start': s, 'end': s + mins(10),
                                       'status': 'AVAILABLE', 'appointment': None})
        for peer in PEERS:
            taken = {s['start'] for s in self.peer_slots if s['peer'] == peer}
            if len([s for s in self.peer_slots if s['peer'] == peer and s['status'] == 'AVAILABLE' and s['start'] > t]) >= 5:
                continue
            wanted = [base + mins(k) for k in (20, 30, 80, 90, 160)]
            tomorrow = (t.astimezone(KENYA) + timedelta(days=1)).replace(hour=10, minute=0, second=0, microsecond=0)
            wanted += [tomorrow + mins(k) for k in (0, 10, 40, 240, 250)]
            for s in wanted:
                s = s.astimezone(timezone.utc)
                if s not in taken:
                    self.peer_slots.append({'id': uid(f'peer-slot/{peer}/{iso(s)}'), 'peer': peer, 'start': s, 'end': s + mins(10),
                                            'status': 'AVAILABLE', 'request': None})

    # -- reading ------------------------------------------------------------
    def find(self, items, id_, what='item'):
        for x in items:
            if x['id'] == id_:
                return x
        raise Refuse(404, 'NOT_FOUND', f'This {what} was not found.')

    def join(self, a, kind='VIDEO'):
        opens, closes, t = a['start'] - mins(15), a['end'] + mins(60), now()
        if a.get('status') not in ACTIVE:
            reason = 'INVALID_STATE'
        else:
            reason = 'NOT_YET_OPEN' if t < opens else 'WINDOW_CLOSED' if t > closes else 'OK'
        return {'eligible': reason == 'OK', 'reason': reason, 'join_open_at': iso(opens), 'join_close_at': iso(closes), 'server_time': iso(t)}

    def chat_end(self, a):
        if a['modality'] == 'CHAT':
            return a['completed_at'] or a['end'] + mins(20)
        return a['completed_at'] + mins(60) if a['completed_at'] else a['end'] + timedelta(hours=24)

    def for_patient(self, a):
        name, specialty, *_ = DOCTORS[a['doctor']]
        return {'id': a['id'], 'appointment_number': a['number'], 'doctor_id': a['doctor'], 'doctor_display_name': name,
                'primary_specialty': specialty, 'profile_picture_size_bytes': 1 if self.photos.get(DOCTORS[a['doctor']][6]) else None,
                'profile_picture_updated_at': iso(self.started), 'modality': a['modality'], 'status': a['status'],
                'start_time': iso(a['start']), 'end_time': iso(a['end']), 'chat_expires_at': iso(self.chat_end(a)),
                'chat_locked': self.chat_end(a) <= now(), 'join': self.join(a), 'patient_present': a['patient_in'],
                'doctor_present': a['doctor_in'], 'clinical_outcome': a['outcome'], 'completed_at': iso(a['completed_at']),
                'lapsed': bool(a['missed_at']), 'missed_at': iso(a['missed_at']), 'server_time': iso(now())}

    def rx(self, a):
        if a['status'] == 'COMPLETED':
            if a['outcome']:
                return {'allowed': False, 'reason': 'DECIDED', 'message': 'The prescription decision is already recorded.'}
            closes = a['completed_at'] + timedelta(hours=24)
            return {'allowed': now() < closes, 'reason': 'OK' if now() < closes else 'WINDOW_CLOSED', 'closes_at': iso(closes)}
        started = a['status'] == 'IN_CONSULTATION' or (a['modality'] == 'CHAT' and a['status'] in ACTIVE and any(
            m['sender_id'] == GRACE for m in self.messages[a['chat']]))
        return {'allowed': started, 'reason': 'OK' if started else 'NOT_STARTED',
                'message': '' if started else 'A prescription can be sent once the consultation has started.'}

    def for_doctor(self, a):
        name, year, sex, _ = PEOPLE[a['patient']]
        if a['patient'] == 'patient-amina':
            name = self.profile['full_name']
        live = a['status'] in ACTIVE and not a['missed_at'] and now() <= a['end'] + mins(60)
        return {'id': a['id'], 'appointment_number': a['number'], 'patient_id': a['patient'], 'patient_display_name': name,
                'patient_age': now().year - year, 'patient_sex': sex, 'modality': a['modality'], 'status': a['status'],
                'doctor_lifecycle': 'DONE' if a['status'] == 'COMPLETED' else 'UPCOMING', 'start_time': iso(a['start']),
                'end_time': iso(a['end']), 'history_access_active': live, 'history_access_from': iso(a['start'] - mins(15)),
                'history_access_until': iso(a['end'] + timedelta(hours=24)), 'chief_complaint': a['why'],
                'clinical_outcome': a['outcome'], 'completed_at': iso(a['completed_at']), 'missed_at': iso(a['missed_at']),
                'conversation_id': a['chat'], 'chat_expires_at': iso(self.chat_end(a)), 'chat_locked': self.chat_end(a) <= now(),
                'join': self.join(a), 'rx': self.rx(a), 'queue_actionable': live, 'patient_present': a['patient_in'],
                'doctor_present': a['doctor_in']}

    def message(self, m):
        return {'id': m['id'], 'sender_id': m['sender_id'], 'content': m['content'], 'sent_at': iso(m['at']),
                'attachment_id': m['attachment'], 'attachment': {'id': m['attachment'], 'display_name': 'Photo', 'mime_type': 'image/jpeg',
                                                                 'size_bytes': len(self.files[m['attachment']][0])} if m['attachment'] else None}

    def for_inbox(self, r):
        name, year, *_ = PEOPLE[r['patient']]
        return {'id': r['id'], 'patient_display_name': peer_name(name), 'patient_age_range': age_range(year), 'start_time': iso(r['start']),
                'end_time': iso(r['end']), 'support_type': r['kind'], 'topic': r['topic'], 'status': r['status'],
                'conversation_id': r['chat'] if r['status'] in ('ACCEPTED', 'COMPLETED') else None, 'call_closed': r['status'] == 'COMPLETED',
                'missed_at': iso(r['end'] + mins(60)) if r['missed'] else None, 'referred_at': iso(r['referred'])}

    def for_requester(self, r):
        return {'id': r['id'], 'peer_id': r['peer'], 'peer_name': PEERS[r['peer']][0], 'start_time': iso(r['start']), 'end_time': iso(r['end']),
                'support_type': r['kind'], 'topic': r['topic'], 'status': r['status'], 'decline_note': r['note'],
                'conversation_id': r['chat'] if r['status'] in ('ACCEPTED', 'COMPLETED') else None, 'call_closed': r['status'] == 'COMPLETED',
                'missed_at': iso(r['end'] + mins(60)) if r['missed'] else None}

    def peer_chat(self, r, user):
        rows = self.peer_messages[r['chat']]
        seen = self.reads.get((r['chat'], user))
        other = PEERS[r['peer']][0] if user != PEERS[r['peer']][4] else peer_name(PEOPLE[r['patient']][0])
        return {'id': r['chat'], 'request_id': r['id'], 'counterpart_name': other, 'support_type': r['kind'], 'request_status': r['status'],
                'start_time': iso(r['start']), 'last_message': rows[-1]['content'] if rows else None,
                'last_message_at': iso(rows[-1]['at']) if rows else None, 'call_closed': r['status'] == 'COMPLETED',
                'unread_count': len([m for m in rows if m['sender_id'] != user and (seen is None or m['at'] > seen)])}

    def peer_message(self, m, user):
        others = [t for (chat, who), t in self.reads.items() if chat == m['conversation_id'] and who != m['sender_id']]
        return {**{k: m[k] for k in ('id', 'conversation_id', 'sender_id', 'content', 'attachment', 'referral')},
                'sent_at': iso(m['at']), 'is_read': m['sender_id'] != user or any(t >= m['at'] for t in others)}

    # -- reading material ---------------------------------------------------
    def write_articles(self, t):
        from content import ARTICLES, QUIZZES, VIDEOS  # tools/showcase/content.py
        for k, x in enumerate(ARTICLES):
            grace = x.get('doctor', False)
            self.articles.append({
                'id': uid('article/' + x['title']), 'article_type': 'DOCTOR' if grace else 'ADMIN', 'status': 'PUBLISHED', 'version': 1,
                'author_name': 'Dr. Grace Otieno' if grace else 'AfyaMkononi Editorial', 'specialty': 'General Practice' if grace else 'Editorial',
                'title': x['title'], 'summary': x['summary'], 'body': x['body'], 'title_sw': x.get('title_sw', ''), 'body_sw': x.get('body_sw', ''),
                'summary_sw': '', 'content_format': 'plain', 'references_list': [], 'topic_key': x['topic'], 'category_name_en': x['label'],
                'category_name_sw': x.get('label_sw', ''), 'published_at': iso(t - timedelta(days=k + 1)), 'cover_image_id': None, 'video_url': None,
                'standalone_quiz': False, 'quiz': None})
        for k, x in enumerate(VIDEOS):
            self.articles.append({
                'id': uid('video/' + x['id']), 'article_type': 'ADMIN', 'status': 'PUBLISHED', 'version': 1, 'title': x['title'],
                'summary': f"A video by {x['by']}.", 'body': f"A video by {x['by']}. It opens in YouTube.", 'author_name': 'AfyaMkononi Editorial',
                'specialty': 'Editorial', 'content_format': 'plain', 'references_list': [], 'topic_key': x['topic'], 'category_name_en': x['label'],
                'category_name_sw': '', 'published_at': iso(t - timedelta(days=10 + k)), 'cover_image_id': None, 'standalone_quiz': False, 'quiz': None,
                'video_url': 'https://www.youtube.com/watch?v=' + x['id']})
        self.quizzes = {}
        for k, q in enumerate(QUIZZES):
            article, revision = uid('quiz/' + q['title']), uid('quiz-revision/' + q['title'])
            rows, answers = [], {}
            for text, options, right, why in q['questions']:
                question = uid('question/' + text)
                choices = [{'id': uid(f'option/{text}/{o}'), 'text_en': o, 'text_sw': ''} for o in options]
                rows.append({'id': question, 'text_en': text, 'text_sw': '', 'options': choices})
                answers[question] = (choices[right]['id'], why)
            self.quizzes[article] = {'revision': revision, 'questions': rows, 'answers': answers}
            self.articles.append({
                'id': article, 'article_type': 'ADMIN', 'status': 'PUBLISHED', 'version': 1, 'title': q['title'], 'summary': q['intro'], 'body': q['intro'],
                'author_name': 'AfyaMkononi Editorial', 'specialty': 'Editorial', 'content_format': 'plain', 'references_list': [],
                'topic_key': q['topic'], 'category_name_en': q['label'], 'category_name_sw': '', 'published_at': iso(t - timedelta(days=30 + k)),
                'cover_image_id': None, 'video_url': None, 'standalone_quiz': True,
                'quiz': {'schema_version': 1, 'included': True, 'revision_id': revision, 'question_count': len(rows)}})


WORLD = World.__new__(World)


# ---------------------------------------------------------------------------
# The routes. Each returns the `data` the real service would, or a Reply.
# ---------------------------------------------------------------------------
class Reply:
    def __init__(self, body, status=200, mime='application/json', headers=None, extra=None):
        self.body, self.status, self.mime, self.headers, self.extra = body, status, mime, headers or {}, extra or {}


ROUTES = []


def route(methods, pattern):
    def add(f):
        ROUTES.append((methods.split('|'), re.compile('^' + pattern + '$'), f))
        return f
    return add


def page(rows, q):
    start = int(q.get('offset', 0))
    return rows[start:start + int(q.get('limit', 100))]


def tokens(role, user):
    def part(x):
        return base64.urlsafe_b64encode(json.dumps(x).encode()).decode().rstrip('=')
    return {'access_token': f"{part({'alg': 'none'})}.{part({'sub': user, 'user_id': user, 'role': role, 'n': time.time_ns()})}.demo",
            'refresh_token': f'demo-refresh.{role}.{user}', 'token_type': 'Bearer', 'expires_in': 86400, 'device_bound': True,
            'user': {'id': user, 'role': role, 'phone_number': '+254700000101'}}


# -- signing in: any address and any six digits ------------------------------
@route('POST', '/auth/patient/(login|register)')
def patient_login(w, me, q, body, _):
    return {'challenge_token': 'demo.PATIENT', 'expires_in': 600}


@route('POST', '/auth/patient/verify-otp')
def patient_verify(w, me, q, body):
    return tokens('PATIENT', AMINA)


@route('POST', '/auth/care/login')
def care_login(w, me, q, body):
    role = 'PEER' if 'peer' in str(body.get('email', '')).lower() or me['app'] == 'PEER' else 'DOCTOR'
    return {'session_token': f'demo.{role}', 'expires_in': 600}


@route('POST', '/auth/care/verify-otp')
def care_verify(w, me, q, body):
    role = 'PEER' if 'PEER' in str(body.get('session_token')) else 'DOCTOR'
    return tokens(role, JOY if role == 'PEER' else GRACE)


@route('POST', '/auth/refresh')
def refresh(w, me, q, body):
    parts = str(body.get('refresh_token', '')).split('.')
    if len(parts) != 3 or parts[0] != 'demo-refresh':
        raise Refuse(401, 'UNAUTHORIZED', 'Please sign in again.')
    return tokens(parts[1], parts[2])


@route('POST', '/auth/password-reset/verify-otp')
def reset_code(w, me, q, body):
    return {'reset_authorization': 'demo', 'expires_in': 600}


@route('POST', '/auth/(doctor|peer)/register')
def register(w, me, q, body, _):
    return {'status': 'PENDING'}


@route('GET', '/legal/documents')
def legal(w, me, q, body):
    text = 'This is the showcase. The real document is on afyamkononi.app.'
    names = {'PATIENT_TERMS': 'Terms of use', 'PATIENT_PRIVACY_NOTICE': 'Privacy notice', 'PATIENT_DATA_SHARING_CONSENT': 'Data sharing consent',
             'DOCTOR_TERMS': 'Doctor terms', 'PEER_TERMS': 'Peer Navigator terms', 'PEER_PRIVACY_NOTICE': 'Peer Navigator privacy notice',
             'PEER_CONDUCT_SAFEGUARDING': 'Conduct and safeguarding'}
    return [{'document_type': k, 'version': '1', 'title': v, 'body': text} for k, v in names.items()]


# -- notifications ------------------------------------------------------------
@route('GET', '/notifications')
def notes(w, me, q, body):
    rows = sorted((n for n in w.notes if n['user_id'] == me['user']), key=lambda n: n['created_at'], reverse=True)
    if 'before_time' in q:
        rows = [n for n in rows if n['created_at'] < iso(when(q['before_time']))]
    if 'after_time' in q:
        rows = [n for n in rows if n['created_at'] > iso(when(q['after_time']))]
    return page(rows, {**q, 'limit': q.get('limit', 25)})


@route('GET', '/notifications/unread-count')
def unread(w, me, q, body):
    return {'unread_count': len([n for n in w.notes if n['user_id'] == me['user'] and not n['read_at']])}


@route('POST', '/notifications/read-all')
def read_all(w, me, q, body):
    rows = [n for n in w.notes if n['user_id'] == me['user'] and not n['read_at']]
    for n in rows:
        n['read_at'] = iso(now())
    return {'marked_count': len(rows)}


@route('POST', '/notifications/([^/]+)/read')
def read_one(w, me, q, body, id_):
    w.find(w.notes, id_)['read_at'] = iso(now())
    return {}


@route('GET|PUT', '/notifications/preferences')
def preferences(w, me, q, body):
    w.prefs.update({k: v for k, v in (body or {}).items() if k in w.prefs})
    return w.prefs


@route('GET', '/notifications/([^/]+)')
def note(w, me, q, body, id_):
    return w.find(w.notes, id_)


# -- the patient ---------------------------------------------------------------
@route('GET|PATCH', '/patients/me')
def patient(w, me, q, body):
    w.profile.update({k: v for k, v in (body or {}).items() if k in w.profile and k not in ('id', 'user_id')})
    return w.profile


@route('GET|POST', '/patients/me/profiles')
def profiles(w, me, q, body):
    if body:
        d = {**{k: None for k in w.profile}, **{k: v for k, v in body.items() if k in w.profile}, 'id': uid(f'dependent/{time.time_ns()}'),
             'user_id': AMINA, 'guardian_patient_id': 'patient-amina'}
        w.dependents.append(d)
        return d
    return [w.profile, *w.dependents]


@route('PATCH', '/patients/me/profiles/([^/]+)')
def dependent(w, me, q, body, id_):
    d = w.find([w.profile, *w.dependents], id_)
    d.update({k: v for k, v in body.items() if k in d and k != 'id'})
    return d


@route('POST', '/grievances')
def complaint(w, me, q, body):
    return Reply({'id': uid(f'complaint/{time.time_ns()}'), 'grievance_number': f'GRV-{now().astimezone(KENYA):%Y%m%d}-00000001', 'status': 'OPEN'}, 201)


@route('GET', '/config/app-version')
def app_version(w, me, q, body):
    return {'doctor_app_min_build': 0}


@route('GET', '/patients/me/appointments')
def my_visits(w, me, q, body):
    if q.get('profile_id') not in (None, 'patient-amina'):
        return []
    mine = [a for a in w.appointments if a['patient'] == 'patient-amina']
    coming = sorted((a for a in mine if a['status'] in ACTIVE and not a['missed_at'] and a['end'] + mins(60) > now()), key=lambda a: a['start'])
    past = sorted((a for a in mine if a not in coming), key=lambda a: a['start'], reverse=True)
    rows = {'upcoming': coming, 'past': past}.get(q.get('status'), coming + past)
    return [w.for_patient(a) for a in page(rows, q)]


@route('GET', '/patients/me/documents')
def my_documents(w, me, q, body):
    rows = []
    for a in w.appointments:
        if a['patient'] != 'patient-amina':
            continue
        name, specialty, *_ = DOCTORS[a['doctor']]
        for d in a['documents']:
            rows.append({'kind': d['kind'], 'id': d['id'], 'appointment_id': a['id'], 'created_at': iso(d['at']), 'mime_type': d['mime'],
                         'page_number': d['page'], 'rx_number': 'RX-' + a['number'][4:] if d['kind'] == 'PRESCRIPTION' else None,
                         'doctor_display_name': name, 'primary_specialty': specialty, 'appointment_number': a['number'], 'modality': a['modality'],
                         'consultation_start': iso(a['start']), 'corrections': d['corrections']})
    return sorted(rows, key=lambda r: r['created_at'], reverse=True)


@route('GET|POST', '/patients/me/data-requests')
def data_requests(w, me, q, body):
    if body:
        w.notes.append({'id': uid(f'dr/{time.time_ns()}'), 'user_id': 'requests', 'created_at': iso(now()), 'read_at': iso(now()),
                        'request_type': body.get('request_type'), 'details': body.get('details'), 'status': 'SUBMITTED'})
    return [n for n in w.notes if n['user_id'] == 'requests']


@route('GET|POST', '/patients/me/qna/questions')
def my_questions(w, me, q, body):
    if body:
        return w.ask(body['question_text'], body.get('category') or 'Other', body.get('channel') or 'DOCTOR', AMINA, now())
    rows = [x for x in w.questions if x['channel'] == (q.get('channel') or 'DOCTOR') and (x['status'] == 'ANSWERED' or x['user'] == AMINA)]
    return page(sorted(rows, key=lambda x: x['answered_at'] or x['created_at'], reverse=True), q)


# -- finding and booking a doctor ----------------------------------------------
def public_doctor(w, id_):
    name, specialty, hospital, years, licence, duty, _ = DOCTORS[id_]
    return {'id': id_, 'full_name': name, 'license_number': licence, 'license_authority': 'KMPDC', 'license_country': 'KE',
            'primary_specialty': specialty, 'experience_years': years, 'current_hospital': hospital, 'qualifications': ['MBChB', 'MMed'] if years > 8 else ['MBChB'],
            'is_on_duty': w.duty if id_ == 'doctor-grace' else duty, 'profile_picture_size_bytes': 1 if w.photos.get(DOCTORS[id_][6]) else None,
            'profile_picture_updated_at': iso(w.started)}


@route('GET', '/doctors')
def doctors(w, me, q, body):
    text = q.get('search', '').lower()
    rows = [public_doctor(w, d) for d, x in DOCTORS.items()
            if text in f'{x[0]} {x[1]}'.lower() and (not q.get('specialty') or q['specialty'].lower() == x[1].lower())]
    return page(rows, q)


@route('GET', '/doctors/([^/]+)/slots')
def open_slots(w, me, q, body, id_):
    return [{'id': s['id'], 'doctor_id': id_, 'start_time': iso(s['start']), 'end_time': iso(s['end'])}
            for s in sorted(w.slots, key=lambda s: s['start']) if s['doctor'] == id_ and s['status'] == 'AVAILABLE' and s['start'] > now()]


@route('GET', '/doctors/([^/]+)')
def doctor_page(w, me, q, body, id_):
    if id_ not in DOCTORS:
        raise Refuse(404, 'NOT_FOUND', 'This doctor was not found.')
    return public_doctor(w, id_)


@route('POST', '/appointments/book')
def book(w, me, q, body):
    s = w.find(w.slots, body.get('slot_id'), 'time')
    if s['status'] != 'AVAILABLE' or s['start'] <= now():
        raise Refuse(409, 'SLOT_TAKEN', 'This time was just taken. Please choose another.')
    slots = list(w.slots)
    a = w.visit('patient-amina', s['doctor'], body.get('modality', 'VIDEO'), s['start'], body.get('chief_complaint') or 'No reason added', '')
    w.slots = slots
    s.update(status='BOOKED', appointment=a['id'])
    kind = 'video' if a['modality'] == 'VIDEO' else 'chat'
    w.notify(AMINA, 'BOOKING_CONFIRMED', 'Booking confirmed', f"Your {kind} consultation with Dr. {DOCTORS[s['doctor']][0]} is booked.", 'APPOINTMENT', a['id'])
    w.notify(DOCTORS[s['doctor']][6], 'BOOKING_CONFIRMED', 'New appointment', f"{w.profile['full_name']} booked a {kind} consultation.", 'APPOINTMENT', a['id'])
    return {'appointment_id': a['id'], 'appointment_number': a['number'], 'status': 'CONFIRMED', 'server_time': iso(now())}


@route('GET', '/appointments/([^/]+)/conversation')
def conversation(w, me, q, body, id_):
    a = w.find(w.appointments, id_, 'visit')
    return {'id': a['chat'], 'appointment_id': id_, 'patient_id': a['patient'], 'patient_display_name': PEOPLE[a['patient']][0],
            'expires_at': iso(w.chat_end(a)), 'is_locked': w.chat_end(a) <= now(), 'modality': a['modality'], 'appointment_status': a['status'],
            'last_message_at': iso(w.messages[a['chat']][-1]['at']) if w.messages[a['chat']] else None}


@route('GET', '/appointments/([^/]+)/consultation')
def consultation(w, me, q, body, id_):
    return {'id': id_}


@route('GET|POST', '/appointments/([^/]+)/prescriptions')
def intake(w, me, q, body, id_):
    a = w.find(w.appointments, id_, 'visit')
    pages = [d for d in a['documents'] if d['kind'] == 'INTAKE']
    if body:
        for k, f in enumerate(body.get('files', [])):
            data = f.get('base64_content') or f.get('base64') or f.get('content') or ''
            w.attach(a, 'INTAKE', None, len(pages) + k + 1, data=base64.b64decode(data.split(',')[-1]), mime=f.get('mime_type', 'image/jpeg'))
        return {'uploaded_count': len(body.get('files', []))}
    return {'documents': [{'id': d['id'], 'page_number': d['page'], 'mime_type': d['mime']} for d in pages], 'editable': a['status'] in ACTIVE}


@route('DELETE', '/appointments/([^/]+)/prescriptions/([^/]+)')
def intake_remove(w, me, q, body, id_, doc):
    a = w.find(w.appointments, id_, 'visit')
    a['documents'] = [d for d in a['documents'] if d['id'] != doc]
    return {}


@route('GET', '/appointments/([^/]+)/documents/([^/]+)')
def document(w, me, q, body, id_, doc):
    if doc not in w.files:
        raise Refuse(404, 'NOT_FOUND', 'This document was not found.')
    return {'download_url': f'/api/v1/demo/files/{doc}'}


@route('GET', '/demo/files/([^/]+)')
def file(w, me, q, body, doc):
    data, mime = w.files[doc]
    return Reply(data, mime=mime)


@route('GET', '/appointments/([^/]+)')
def visit(w, me, q, body, id_):
    a = w.find(w.appointments, id_, 'visit')
    return w.for_patient(a) if me['role'] == 'PATIENT' else w.for_doctor(a)


# -- the consultation -----------------------------------------------------------
@route('GET', '/consultations/([^/]+)/join-eligibility')
def eligibility(w, me, q, body, id_):
    return w.join(w.find(w.appointments, id_, 'visit'))


@route('POST', '/consultations/([^/]+)/rtc-token')
def rtc(w, me, q, body, id_):
    a = w.find(w.appointments, id_, 'visit')
    state = w.join(a)
    if not state['eligible']:
        raise Refuse(409, state['reason'], 'This consultation cannot be joined right now.')
    a['patient_in' if me['role'] == 'PATIENT' else 'doctor_in'] = True
    a['status'] = 'IN_CONSULTATION'
    return {'app_id': 'showcase', 'channel_name': 'showcase', 'token': 'showcase', 'uid': 1, 'expires_in': 3600}


@route('GET|POST', '/consultations/([^/]+)/prescription')
def prescribe(w, me, q, body, id_):
    a = w.find(w.appointments, id_, 'visit')
    pages = [d for d in a['documents'] if d['kind'] == 'PRESCRIPTION']
    if not body:
        return [{'id': d['id'], 'page_number': d['page']} for d in pages]
    rule = w.rx(a)
    if not rule['allowed']:
        raise Refuse(409, rule['reason'], rule.get('message') or 'The time for sending a prescription has passed.')
    d = w.attach(a, 'PRESCRIPTION', None, len(pages) + 1, body.get('doctor_notes'), base64.b64decode(body['base64_photo'].split(',')[-1]),
                 body.get('mime_type') or 'image/jpeg')
    return Reply({'id': d['id'], 'page_number': d['page'], 'rx_number': 'RX-' + a['number'][4:], 'status': 'STORED'}, 201)


@route('POST', '/consultations/([^/]+)/prescription/corrections')
def correct(w, me, q, body, id_):
    a = w.find(w.appointments, id_, 'visit')
    for d in a['documents']:
        if d['kind'] == 'PRESCRIPTION':
            d['corrections'].append({'note': body['note'], 'created_at': iso(now())})
    w.notify(PEOPLE[a['patient']][3], 'PRESCRIPTION_CORRECTED', 'Note about your prescription', 'Your doctor added a note. Open Health Records.', 'APPOINTMENT', id_)
    return {}


@route('POST', '/consultations/([^/]+)/(complete|complete-no-rx)')
def complete(w, me, q, body, id_, how):
    a = w.find(w.appointments, id_, 'visit')
    outcome = 'COMPLETED_NO_RX' if how == 'complete-no-rx' else body.get('outcome', 'COMPLETED_WITH_RX')
    if a['outcome'] and a['outcome'] != outcome:
        raise Refuse(409, 'ALREADY_COMPLETED', 'The outcome is already recorded.')
    if outcome == 'COMPLETED_WITH_RX' and not any(d['kind'] == 'PRESCRIPTION' for d in a['documents']):
        raise Refuse(422, 'NO_PAGES', 'Send the prescription pages first.')
    a.update(status='COMPLETED', outcome=outcome, completed_at=a['completed_at'] or now(), missed_at=None)
    user = PEOPLE[a['patient']][3]
    if outcome == 'COMPLETED_WITH_RX':
        w.notify(user, 'PRESCRIPTION_AVAILABLE', 'Prescription ready', 'Your doctor has sent a prescription to Health Records.', 'APPOINTMENT', id_)
    else:
        w.notify(user, 'CONSULTATION_COMPLETED', 'Consultation completed', 'Thank you. Your doctor has finished your consultation.', 'APPOINTMENT', id_)
    return w.for_doctor(a)


# -- chat -------------------------------------------------------------------------
def visit_of(w, chat):
    for a in w.appointments:
        if a['chat'] == chat:
            return a
    raise Refuse(404, 'NOT_FOUND', 'This chat was not found.')


def answer_later(w, act):
    """People without an app in the showcase answer by themselves."""
    def run():
        with LOCK:
            act()
    timer = threading.Timer(5, run)
    timer.daemon = True
    timer.start()


@route('GET|POST', '/chat/([^/]+)/messages')
def chat(w, me, q, body, id_):
    a = visit_of(w, id_)
    rows = w.messages[id_]
    patient, doctor = PEOPLE[a['patient']][3], DOCTORS[a['doctor']][6]
    other = doctor if me['user'] == patient else patient
    if body:
        if w.chat_end(a) <= now():
            raise Refuse(409, 'CHAT_CLOSED', 'This chat has ended.')
        m = w.say(a, me['user'], body['content'])
        if other in (AMINA, GRACE):
            who = 'your doctor' if other == patient else w.profile['full_name']
            w.notify(other, 'NEW_CHAT_MESSAGE', f'New message from {who}', 'Open the chat to read it.', 'APPOINTMENT', a['id'])
        else:
            answer_later(w, lambda: w.say(a, other, REPLIES[len(rows) % len(REPLIES)]))
        return Reply(w.message(m), 201)
    if 'before_time' in q:
        rows = [m for m in rows if m['at'] < when(q['before_time'])]
    if 'after_time' in q:
        rows = [m for m in rows if m['at'] > when(q['after_time'])]
    seen = w.reads.get((id_, other))
    return Reply([w.message(m) for m in rows], headers={'X-Chat-Read-Up-To': iso(seen)} if seen else {})


@route('POST', '/chat/([^/]+)/attachments')
def chat_photo(w, me, q, body, id_):
    a = visit_of(w, id_)
    doc = uid(f'chat-photo/{time.time_ns()}')
    w.files[doc] = (base64.b64decode(body['base64_content']), body.get('mime_type', 'image/jpeg'))
    return Reply(w.message(w.say(a, me['user'], '', attachment=doc)), 201)


@route('GET', '/(chat|peer-chats)/([^/]+)/messages/([^/]+)/attachment')
def chat_photo_read(w, me, q, body, kind, id_, message):
    m = w.find(w.messages[id_] if kind == 'chat' else w.peer_messages[id_], message, 'photo')
    doc = m['attachment'] if isinstance(m['attachment'], str) else m['attachment']['id']
    data, mime = w.files[doc]
    return {'base64_content': base64.b64encode(data).decode(), 'mime_type': mime}


@route('POST', '/(chat|peer-chats)/([^/]+)/read')
def chat_read(w, me, q, body, _, id_):
    w.reads[(id_, me['user'])] = now()
    return {}


# -- the doctor ----------------------------------------------------------------------
@route('GET|PATCH', '/doctor/profile')
def doctor_profile(w, me, q, body):
    if body and body.get('full_name'):
        w.doctor_name = body['full_name']
    return {'id': 'doctor-grace', 'user_id': GRACE, 'full_name': w.doctor_name, 'license_number': 'A12345', 'license_authority': 'KMPDC',
            'license_country': 'KE', 'current_hospital': 'Umoja Youth Clinic', 'primary_specialty': 'General Practice', 'is_verified': True,
            'professional_verification_status': 'VERIFIED', 'professional_verification_note': None, 'qualifications': ['MBChB', 'MMed Family Medicine']}


@route('GET|PUT', '/doctor/duty')
def duty(w, me, q, body):
    if body:
        w.duty = body.get('is_on_duty') is True
    return {'is_on_duty': w.duty}


@route('GET', '/doctor/appointments')
def queue(w, me, q, body):
    mine = [a for a in w.appointments if a['doctor'] == 'doctor-grace']
    coming = sorted((a for a in mine if a['status'] in ACTIVE and not a['missed_at'] and now() <= a['end'] + mins(60)), key=lambda a: a['start'])
    past = sorted((a for a in mine if a not in coming), key=lambda a: a['start'], reverse=True)
    rows = {'history': past, 'upcoming': coming}.get(q.get('view'), coming + past)
    return [w.for_doctor(a) for a in page(rows, q)]


@route('GET', '/doctor/chats')
def doctor_chats(w, me, q, body):
    rows = [a for a in w.appointments if a['doctor'] == 'doctor-grace' and w.messages[a['chat']]]
    rows.sort(key=lambda a: w.messages[a['chat']][-1]['at'], reverse=True)
    return page([conversation(w, me, q, body, a['id']) for a in rows], q)


@route('GET|POST', '/doctor/slots')
def doctor_slots(w, me, q, body):
    if body:
        start, end = when(body['start_time']), when(body['end_time'])
        if start <= now():
            raise Refuse(422, 'IN_THE_PAST', 'Choose a time that is still to come.')
        if any(s['doctor'] == 'doctor-grace' and s['status'] != 'CANCELLED' and s['start'] < end and start < s['end'] for s in w.slots):
            raise Refuse(409, 'OVERLAP', 'You already have a slot at this time.')
        s = {'id': uid(f'slot/new/{time.time_ns()}'), 'doctor': 'doctor-grace', 'start': start, 'end': end, 'status': 'AVAILABLE', 'appointment': None}
        w.slots.append(s)
        rows = [s]
    else:
        rows = sorted((s for s in w.slots if s['doctor'] == 'doctor-grace' and (not q.get('day') or s['start'].astimezone(KENYA).strftime('%Y-%m-%d') == q['day'])),
                      key=lambda s: s['start'])
    out = []
    for s in rows:
        a = next((x for x in w.appointments if x['id'] == s['appointment']), None)
        out.append({'id': s['id'], 'doctor_id': 'doctor-grace', 'status': s['status'], 'bookable': s['status'] == 'AVAILABLE' and s['start'] > now(),
                    'start_time': iso(s['start']), 'end_time': iso(s['end']), 'appointment_id': s['appointment'], 'patient_id': a and a['patient'],
                    'patient_display_name': PEOPLE[a['patient']][0] if a else None})
    return Reply(out[0], 201) if body else page(out, q)


@route('PATCH|DELETE', '/doctor/slots/([^/]+)')
def doctor_slot(w, me, q, body, id_):
    s = w.find(w.slots, id_, 'slot')
    if s['status'] == 'BOOKED':
        raise Refuse(409, 'BOOKED', 'A patient has booked this slot.')
    s['status'] = body['status'] if body else 'CANCELLED'
    return {'id': id_, 'status': s['status']}


@route('GET', '/doctor/consultations/([^/]+)/summary')
def summary(w, me, q, body, id_):
    a = w.find(w.appointments, id_, 'visit')

    def rows(kind):
        return [{'id': d['id'], 'page_number': d['page'], 'mime_type': d['mime'], 'created_at': iso(d['at']), 'doctor_notes': d['note'],
                 'is_no_rx_required': False} for d in a['documents'] if d['kind'] == kind]
    return {'chief_complaint': a['why'], 'clinical_notes': a['note'] or None, 'documents': rows('INTAKE'), 'prescriptions': rows('PRESCRIPTION'),
            'files_access_ended': False}


@route('GET', '/doctor/appointments/([^/]+)/patient-history(?:/([^/]+))?')
def history(w, me, q, body, id_, episode):
    a = w.find(w.appointments, id_, 'visit')
    past = sorted((v for v in w.appointments if v['patient'] == a['patient'] and v['id'] != id_ and v['status'] == 'COMPLETED'), key=lambda v: v['start'], reverse=True)

    def row(v):
        rx = [d for d in v['documents'] if d['kind'] == 'PRESCRIPTION']
        return {'historical_appointment_id': v['id'], 'historical_consultation_id': v['id'], 'date': iso(v['start']), 'doctor_name': 'Dr. ' + DOCTORS[v['doctor']][0],
                'specialty': DOCTORS[v['doctor']][1], 'presenting_problem': v['why'], 'status': 'COMPLETED', 'prescription_available': bool(rx),
                'document_count': len(v['documents']) - len(rx), 'files_access_ended': False}
    if not episode:
        return page([row(v) for v in past], q)
    v = w.find(past, episode, 'visit')
    files = summary(w, me, q, body, episode)
    return {**row(v), 'clinical_notes': v['note'] or None, 'documents': files['documents'], 'prescription_pages': files['prescriptions']}


# Doctors and Peer Navigators each see and answer only what was sent to them.
@route('GET', '/(doctor|peer)/qna/questions')
def open_questions(w, me, q, body, who):
    rows = [x for x in w.questions if x['channel'] == who.upper() and q.get('status') in (None, 'ALL', x['status'])]
    return page(sorted(rows, key=lambda x: (x['status'] != 'OPEN', x['created_at'])), q)


@route('POST', '/(doctor|peer)/qna/questions/([^/]+)/answers')
def answer(w, me, q, body, who, id_):
    x = w.find([x for x in w.questions if x['channel'] == who.upper()], id_, 'question')
    if x['status'] == 'ANSWERED':
        raise Refuse(409, 'ANSWERED', 'Someone else has already answered this question.')
    by = {'answering_peer': 'Joy Atieno'} if who == 'peer' else {
        'answering_doctor': w.doctor_name, 'answering_doctor_verified': True, 'answering_doctor_specialty': 'General Practice'}
    x.update(by, status='ANSWERED', answer_text=body['answer_text'], answered_at=iso(now()))
    return x


@route('GET|POST', '/doctor/articles')
def doctor_articles(w, me, q, body):
    if body:
        c = body['content']
        x = {'id': uid(f'article/{time.time_ns()}'), 'article_type': 'DOCTOR', 'status': 'DRAFT', 'version': 1, 'author_name': w.doctor_name,
             'specialty': 'General Practice', 'title': c['title'], 'summary': c['summary'], 'body': c['body'], 'references_list': c.get('references_list', []),
             'title_sw': '', 'body_sw': '', 'summary_sw': '', 'content_format': 'plain', 'topic_key': (c.get('extras') or {}).get('topic_key'),
             'category_name_en': '', 'category_name_sw': '', 'published_at': None, 'cover_image_id': None, 'video_url': None, 'standalone_quiz': False,
             'quiz': None, 'updated_at': iso(now())}
        w.articles.insert(0, x)
        return Reply(x, 201)
    return page([x for x in w.articles if x['article_type'] == 'DOCTOR'], q)


@route('GET|PATCH', '/doctor/articles/([^/]+)')
def doctor_article(w, me, q, body, id_):
    x = w.find(w.articles, id_, 'article')
    if body:
        x.update({k: body['content'][k] for k in ('title', 'summary', 'body', 'references_list') if k in body['content']}, version=x['version'] + 1)
    return x


@route('POST', '/doctor/articles/([^/]+)/(publish|archive)')
def doctor_article_move(w, me, q, body, id_, move):
    x = w.find(w.articles, id_, 'article')
    x.update(status='PUBLISHED' if move == 'publish' else 'ARCHIVED', version=x['version'] + 1, published_at=x['published_at'] or iso(now()))
    return x


# -- peer navigators ------------------------------------------------------------------
@route('GET|PATCH', '/peer/profile')
def peer_profile(w, me, q, body):
    w.peer_profile.update({k: v for k, v in (body or {}).items() if k in w.peer_profile and k != 'id'})
    return w.peer_profile


@route('GET', '/peer/requests')
def inbox(w, me, q, body):
    rows = [r for r in w.requests if r['peer'] == 'peer-brian' and q.get('status') in (None, r['status']) and r['status'] != 'CANCELLED']
    return [w.for_inbox(r) for r in sorted(rows, key=lambda r: r['start'])]


@route('POST', '/peer/requests/([^/]+)/(accept|decline|complete)')
def decide(w, me, q, body, id_, move):
    r = w.find(w.requests, id_, 'request')
    r['status'] = {'accept': 'ACCEPTED', 'decline': 'DECLINED', 'complete': 'COMPLETED'}[move]
    r['note'] = (body or {}).get('note')
    for s in w.peer_slots:
        if s['request'] == id_:
            s.update({'accept': {'status': 'BOOKED'}, 'decline': {'status': 'AVAILABLE', 'request': None}}.get(move, {}))
    user = PEOPLE[r['patient']][3]
    if move == 'accept':
        w.notify(user, 'PEER_REQUEST_ACCEPTED', 'Peer support accepted', 'Joy Atieno accepted your request. You can chat now.', 'PEER_REQUEST', id_)
        if user != AMINA:
            answer_later(w, lambda: w.peer_say(r, user, 'Hi Joy! Thank you for accepting my request.'))
    elif move == 'decline':
        w.notify(user, 'PEER_REQUEST_DECLINED', 'Peer support request', 'Joy cannot take this one. Please choose another time.', 'PEER_REQUEST', id_)
    return w.for_inbox(r)


@route('GET|POST', '/peer/slots')
def my_slots(w, me, q, body):
    if body:
        start = when(body['start_time'])
        if any(s['peer'] == 'peer-brian' and s['start'] == start for s in w.peer_slots):
            raise Refuse(409, 'OVERLAP', 'You already have a slot at this time.')
        s = {'id': uid(f'peer-slot/new/{time.time_ns()}'), 'peer': 'peer-brian', 'start': start, 'end': start + mins(10), 'status': 'AVAILABLE', 'request': None}
        w.peer_slots.append(s)
        rows = [s]
    else:
        rows = [s for s in w.peer_slots if s['peer'] == 'peer-brian' and when(q['from']) <= s['start'] < when(q['to'])]
    out = [{'id': s['id'], 'peer_id': 'peer-brian', 'status': s['status'], 'start_time': iso(s['start']), 'end_time': iso(s['end'])}
           for s in sorted(rows, key=lambda s: s['start'])]
    return Reply(out[0], 201) if body else out


@route('DELETE', '/peer/slots/([^/]+)')
def drop_slot(w, me, q, body, id_):
    w.peer_slots = [s for s in w.peer_slots if s['id'] != id_]
    return {}


@route('GET', '/peer/referral-doctors')
def referral_doctors(w, me, q, body):
    rows = []
    for id_, (name, specialty, hospital, *_) in DOCTORS.items():
        if q.get('search', '').lower() not in f'{name} {specialty}'.lower() or q.get('specialty', specialty) != specialty:
            continue
        free = open_slots(w, me, q, None, id_)
        rows.append({'id': id_, 'full_name': name, 'primary_specialty': specialty, 'current_hospital': hospital,
                     'profile_picture_updated_at': iso(w.started) if w.photos.get(DOCTORS[id_][6]) else None, 'next_available': free[0]['start_time'] if free else None})
    return rows


@route('GET', '/peers')
def peers(w, me, q, body):
    rows = []
    for id_, (name, county, organization, bio, _) in PEERS.items():
        free = sorted(s['start'] for s in w.peer_slots if s['peer'] == id_ and s['status'] == 'AVAILABLE' and s['start'] > now())
        rows.append({'id': id_, 'full_name': name, 'county': county, 'organization': organization, 'bio': bio, 'next_available': iso(free[0]) if free else None})
    return rows


@route('GET', '/peers/([^/]+)/slots')
def peer_open(w, me, q, body, id_):
    return [{'id': s['id'], 'start_time': iso(s['start']), 'end_time': iso(s['end'])} for s in sorted(w.peer_slots, key=lambda s: s['start'])
            if s['peer'] == id_ and s['status'] == 'AVAILABLE' and s['start'] > now()]


@route('GET|POST', '/peer-requests')
def ask_peer(w, me, q, body):
    if body:
        s = w.find(w.peer_slots, body['slot_id'], 'time')
        if s['status'] != 'AVAILABLE':
            raise Refuse(409, 'SLOT_TAKEN', 'This time was just taken. Please choose another.')
        slots = list(w.peer_slots)
        r = w.request('patient-amina', s['peer'], body['support_type'], s['start'], body.get('topic', ''), 'PENDING')
        w.peer_slots = slots
        s.update(status='REQUESTED', request=r['id'])
        if s['peer'] == 'peer-brian':
            w.notify(JOY, 'PEER_REQUEST_NEW', 'New support request', 'Amina W. has requested a support session with you.', 'PEER_REQUEST', r['id'])
        else:
            def accept():
                r['status'] = 'ACCEPTED'
                w.notify(AMINA, 'PEER_REQUEST_ACCEPTED', 'Peer support accepted', f"{PEERS[r['peer']][0]} accepted your request.", 'PEER_REQUEST', r['id'])
                w.peer_say(r, PEERS[r['peer']][4], 'Hi Amina! I am glad you reached out. How are you today?')
            answer_later(w, accept)
        return Reply(w.for_requester(r), 201)
    rows = [r for r in w.requests if r['patient'] == 'patient-amina']
    return [w.for_requester(r) for r in sorted(rows, key=lambda r: r['start'], reverse=True)]


@route('POST', '/peer-requests/([^/]+)/cancel')
def cancel_request(w, me, q, body, id_):
    r = w.find(w.requests, id_, 'request')
    r['status'] = 'CANCELLED'
    for s in w.peer_slots:
        if s['request'] == id_:
            s.update(status='AVAILABLE', request=None)
    w.notify(JOY, 'PEER_REQUEST_CANCELLED', 'Request cancelled', 'A support request was cancelled and your slot is open again.', 'PEER_REQUEST', id_)
    return w.for_requester(r)


@route('GET', '/peer-requests/([^/]+)/call')
def peer_call(w, me, q, body, id_):
    r = w.find(w.requests, id_, 'request')
    return {'join': w.join({'start': r['start'], 'end': r['end'], 'status': 'CONFIRMED' if r['status'] == 'ACCEPTED' else r['status']}), 'session_status': None}


@route('POST', '/peer-requests/([^/]+)/rtc-token')
def peer_rtc(w, me, q, body, id_):
    state = peer_call(w, me, q, body, id_)['join']
    if not state['eligible']:
        raise Refuse(409, state['reason'], 'This call cannot be joined right now.')
    return {'app_id': 'showcase', 'channel_name': 'showcase', 'token': 'showcase', 'uid': 1, 'expires_in': 3600}


@route('GET', '/peer-chats')
def peer_chats(w, me, q, body):
    rows = [r for r in w.requests if r['status'] in ('ACCEPTED', 'COMPLETED') and
            (r['peer'] == 'peer-brian' if me['role'] == 'PEER' else r['patient'] == 'patient-amina')]
    return sorted((w.peer_chat(r, me['user']) for r in rows), key=lambda c: c['last_message_at'] or c['start_time'], reverse=True)


def request_of(w, chat):
    for r in w.requests:
        if r['chat'] == chat:
            return r
    raise Refuse(404, 'NOT_FOUND', 'This chat was not found.')


@route('GET|POST', '/peer-chats/([^/]+)/messages')
def peer_talk(w, me, q, body, id_):
    r = request_of(w, id_)
    if not body:
        w.reads[(id_, me['user'])] = now()
        return [w.peer_message(m, me['user']) for m in w.peer_messages[id_]]
    m = w.peer_say(r, me['user'], body['content'])
    patient, peer = PEOPLE[r['patient']][3], PEERS[r['peer']][4]
    other = peer if me['user'] == patient else patient
    if other in (AMINA, JOY):
        w.notify(other, 'NEW_CHAT_MESSAGE', 'New message', 'You have a new message in your peer support chat.', 'PEER_CHAT', id_)
    else:
        answer_later(w, lambda: w.peer_say(r, other, REPLIES[len(w.peer_messages[id_]) % len(REPLIES)]))
    return Reply(w.peer_message(m, me['user']), 201)


@route('POST', '/peer-chats/([^/]+)/attachments')
def peer_photo(w, me, q, body, id_):
    doc = uid(f'peer-photo/{time.time_ns()}')
    data = base64.b64decode(body['base64_content'])
    w.files[doc] = (data, body.get('mime_type', 'image/jpeg'))
    m = w.peer_say(request_of(w, id_), me['user'], '', attachment={'id': doc, 'mime_type': 'image/jpeg', 'size_bytes': len(data)})
    return Reply(w.peer_message(m, me['user']), 201)


@route('POST', '/peer-chats/([^/]+)/referrals')
def refer(w, me, q, body, id_):
    r = request_of(w, id_)
    name, specialty, *_ = DOCTORS[body['doctor_id']]
    r['referred'] = now()
    m = w.peer_say(r, JOY, f'Doctor referral: Dr. {name}', referral={
        'id': uid(f'referral/{time.time_ns()}'), 'doctor_id': body['doctor_id'], 'doctor_name': 'Dr. ' + name, 'doctor_specialty': specialty,
        'doctor_has_photo': bool(w.photos.get(DOCTORS[body['doctor_id']][6])), 'reason': body.get('reason', ''), 'peer_name': 'Joy Atieno', 'recommended_within_days': 7})
    w.notify(PEOPLE[r['patient']][3], 'PEER_REFERRAL', 'A doctor was recommended', f'Joy recommends Dr. {name}.', 'PEER_CHAT', id_)
    return Reply(w.peer_message(m, me['user']), 201)


# -- reading and places ------------------------------------------------------------------
@route('GET', '/articles/([^/]+)/quiz')
def quiz(w, me, q, body, id_):
    x = w.quizzes.get(id_)
    if not x:
        raise Refuse(404, 'NOT_FOUND', 'This quiz was not found.')
    return {'schema_version': 1, 'included': True, 'article_id': id_, 'revision_id': x['revision'], 'questions': x['questions'], 'question_count': len(x['questions'])}


@route('POST', '/articles/([^/]+)/quiz/check')
def quiz_check(w, me, q, body, id_):
    x = w.quizzes[id_]
    right, why = x['answers'][body['question_id']]
    return {'schema_version': 1, 'article_id': id_, 'revision_id': x['revision'], 'question_id': body['question_id'], 'correct_option_id': right,
            'correct': body['selected_option_id'] == right, 'explanation_en': why, 'explanation_sw': ''}


@route('GET', '/articles')
def articles(w, me, q, body):
    text = q.get('search', '').lower()
    kind = q.get('kind')
    rows = [x for x in w.articles if x['status'] == 'PUBLISHED' and (not q.get('topic') or x['topic_key'] == q['topic']) and
            text in f"{x['title']} {x['title_sw'] if 'title_sw' in x else ''} {x['summary']}".lower() and
            (x['standalone_quiz'] if kind == 'quiz' else x['video_url'] if kind == 'video' else not (x['standalone_quiz'] or x['video_url']))]
    return Reply([] if 'before_time' in q else rows, extra={'next_cursor': None})


@route('GET', '/articles/([^/]+)')
def article(w, me, q, body, id_):
    return w.find(w.articles, id_, 'article')


def place(x):
    t = now().astimezone(KENYA)
    days = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN']
    today = days[t.weekday()]
    hours = {d: {'all_day': x['hours'] == '24', 'periods': [] if x['hours'] == '24' or (d == 'SUN' and not x.get('sunday')) else
                 [{'open': x['hours'][:5], 'close': x['hours'][6:]}]} for d in days}
    status = {'today': today, 'state': 'OPEN_24_HOURS', 'next_change_at': None, 'next_change_local_time': None, 'next_change_day_offset': None, 'next_change_weekday': None}
    if x['hours'] != '24':
        clock, periods = t.strftime('%H:%M'), hours[today]['periods']
        if periods and periods[0]['open'] <= clock < periods[0]['close']:
            status.update(state='OPEN', next_change_local_time=periods[0]['close'], next_change_day_offset=0, next_change_weekday=today)
        else:
            ahead = 0 if periods and clock < periods[0]['open'] else next(k for k in range(1, 8) if hours[days[(t.weekday() + k) % 7]]['periods'])
            day = days[(t.weekday() + ahead) % 7]
            status.update(state='CLOSED', next_change_local_time=hours[day]['periods'][0]['open'], next_change_day_offset=ahead, next_change_weekday=day)
    return {**{k: x[k] for k in ('name', 'description', 'county', 'location_text', 'contact_phone', 'services', 'youth_friendly')}, 'id': uid('place/' + x['name']),
            'google_maps_url': 'https://www.google.com/maps/search/?api=1&query=' + x['county'], 'opening_hours': hours, 'status': status, 'image_url': None}


@route('GET', '/facilities')
def places(w, me, q, body):
    from content import PLACES
    codes = set(filter(None, q.get('services', '').split(',')))
    rows = [place(x) for x in PLACES if q.get('search', '').lower() in f"{x['name']} {x['county']} {x['location_text']}".lower() and
            (not codes or codes & {s['code'] for s in x['services']}) and (q.get('youth_friendly') != 'true' or x['youth_friendly'])]
    return Reply(page(rows, q), extra={'total': len(rows), 'next_offset': None})


@route('GET', '/facilities/([^/]+)')
def place_page(w, me, q, body, id_):
    from content import PLACES
    return w.find([place(x) for x in PLACES], id_, 'facility')


# -- photos ----------------------------------------------------------------------------------
@route('GET|POST|DELETE', '/(patients/me|doctor/profile|peer/profile)/photo')
def own_photo(w, me, q, body, _):
    if q.get('profile_id') not in (None, 'patient-amina') or me['method'] == 'GET' and not w.photos.get(me['user']):
        raise Refuse(404, 'NOT_FOUND', 'No photo.')
    if me['method'] == 'GET':
        return Reply(w.photos[me['user']], mime='image/jpeg')
    w.photos[me['user']] = base64.b64decode(body['base64_content']) if body else None
    return {}


def photo_of(w, user):
    if not w.photos.get(user):
        raise Refuse(404, 'NOT_FOUND', 'No photo.')
    return Reply(w.photos[user], mime='image/jpeg')


@route('GET', '/doctors/([^/]+)/photo')
def doctor_photo(w, me, q, body, id_):
    return photo_of(w, DOCTORS[id_][6])


@route('GET', '/peers/([^/]+)/photo')
def peer_photo_public(w, me, q, body, id_):
    return photo_of(w, PEERS[id_][4])


@route('GET', '/appointments/([^/]+)/counterpart-photo')
def visit_photo(w, me, q, body, id_):
    a = w.find(w.appointments, id_, 'visit')
    return photo_of(w, DOCTORS[a['doctor']][6] if me['role'] == 'PATIENT' else PEOPLE[a['patient']][3])


@route('GET', '/peer-requests/([^/]+)/counterpart-photo')
def request_photo(w, me, q, body, id_):
    r = w.find(w.requests, id_, 'request')
    # A peer sees a first name only, never the patient's picture.
    if me['role'] == 'PEER':
        raise Refuse(404, 'NOT_FOUND', 'No photo.')
    return photo_of(w, PEERS[r['peer']][4])


@route('POST', '/demo/reset')
def restart(w, me, q, body):
    w.reset()
    return {'reset': True}


@route('GET', '/demo/health')
def health(w, me, q, body):
    return {'ok': True, 'visits': len(w.appointments), 'since': iso(w.started)}


class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *_):
        pass

    def who(self):
        token = self.headers.get('Authorization', '')[7:].split('.')
        me = {'user': None, 'role': None, 'app': self.headers.get('X-Client-Type', ''), 'method': self.command}
        if len(token) == 3 and token[2] == 'demo':
            claims = json.loads(base64.urlsafe_b64decode(token[1] + '=' * (-len(token[1]) % 4)))
            me.update(user=claims['user_id'], role=claims['role'])
        return me

    def answer(self):
        url = urlsplit(self.path)
        path = unquote(url.path).removeprefix('/api/v1')
        query = {k: v[-1] for k, v in parse_qs(url.query, keep_blank_values=True).items()}
        raw = self.rfile.read(int(self.headers.get('Content-Length') or 0))
        try:
            body = json.loads(raw) if raw else None
        except ValueError:
            body = None
        try:
            me = self.who()
            if not me['user'] and not re.match(r'/(auth|legal|demo)/', path) and path != '/client-errors':
                raise Refuse(401, 'UNAUTHORIZED', 'Please sign in.')
            with LOCK:
                WORLD.refill()
                for methods, pattern, handle in ROUTES:
                    m = pattern.match(path)
                    if m and self.command in methods:
                        reply = handle(WORLD, me, query, body, *m.groups())
                        break
                else:
                    if self.command == 'GET':
                        print('no route for', self.command, path, flush=True)
                        raise Refuse(404, 'NOT_FOUND', 'Not part of the showcase.')
                    reply = {}  # receipts, telemetry, device registration, logout
        except Refuse as e:
            reply = Reply({'success': False, 'error': {'code': e.code, 'message': e.message}}, e.status, headers={'raw': '1'})
        except Exception as e:  # keep the demonstration going
            print('failed', self.command, path, repr(e), flush=True)
            reply = Reply({'success': False, 'error': {'code': 'SHOWCASE', 'message': 'The showcase could not do that.'}}, 500, headers={'raw': '1'})
        if not isinstance(reply, Reply):
            reply = Reply(reply)
        data = reply.body
        if not isinstance(data, bytes):
            whole = data if reply.headers.pop('raw', None) else {'success': True, 'data': data, **reply.extra}
            data = json.dumps(whole).encode()
        if LOG:
            print(self.command, path, reply.status, me['user'] if 'me' in locals() else '-', flush=True)
            if path == '/client-errors':
                print('app reported', str(body)[:600], flush=True)
        self.send_response(reply.status)
        self.send_header('Content-Type', reply.mime)
        self.send_header('Content-Length', str(len(data)))
        for k, v in reply.headers.items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = answer


def main():
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8787
    sys.path.insert(0, HERE)
    WORLD.reset()
    # This computer only: nothing on the network can reach it.
    server = ThreadingHTTPServer(('127.0.0.1', port), Handler)
    server.daemon_threads = True
    print(f'Showcase ready on http://127.0.0.1:{port}', flush=True)
    server.serve_forever()


if __name__ == '__main__':
    main()
