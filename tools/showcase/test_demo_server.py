# Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.
"""Walks the showcase story against a running demo server's own code.

    python tools/showcase/test_demo_server.py
"""
import base64
import json
import os
import sys
import threading
import unittest
import urllib.error
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import demo_server as demo  # noqa: E402

demo.answer_later = lambda w, act: act()  # no waiting in tests
demo.WORLD.reset()
SERVER = demo.ThreadingHTTPServer(('127.0.0.1', 0), demo.Handler)
SERVER.daemon_threads = True
threading.Thread(target=SERVER.serve_forever, daemon=True).start()
BASE = f'http://127.0.0.1:{SERVER.server_port}/api/v1'
WHO = {'patient': demo.tokens('PATIENT', demo.AMINA), 'doctor': demo.tokens('DOCTOR', demo.GRACE), 'peer': demo.tokens('PEER', demo.JOY)}


def call(who, method, path, body=None):
    r = urllib.request.Request(BASE + path, method=method, data=json.dumps(body).encode() if body is not None else None)
    if who:
        r.add_header('Authorization', 'Bearer ' + WHO[who]['access_token'])
    try:
        with urllib.request.urlopen(r) as x:
            raw = x.read()
            return x.status, json.loads(raw)['data'] if 'json' in x.headers['Content-Type'] else raw
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())['error']['code']


class Story(unittest.TestCase):
    def setUp(self):
        demo.WORLD.reset()

    def ok(self, who, method, path, body=None, status=(200, 201)):
        code, data = call(who, method, path, body)
        self.assertIn(code, status, f'{method} {path}: {code} {data}')
        return data

    def test_a_complaint_gets_a_reference(self):
        self.assertRegex(self.ok('patient', 'POST', '/grievances', {'target': 'APP'})['grievance_number'], r'^GRV-\d{8}-\d{8}$')

    def test_every_screen_has_something_to_show(self):
        for who, paths in {
            'patient': ['/patients/me', '/patients/me/profiles', '/patients/me/appointments?status=upcoming', '/patients/me/appointments?status=past',
                        '/patients/me/documents', '/patients/me/qna/questions', '/patients/me/qna/questions?channel=PEER', '/doctors', '/peers', '/peer-requests', '/facilities', '/notifications',
                        '/articles?topic=PREP', '/articles?kind=quiz', '/articles?kind=video', '/notifications/preferences'],
            'doctor': ['/doctor/profile', '/doctor/duty', '/doctor/appointments?view=all', '/doctor/appointments?view=history', '/doctor/slots?limit=100',
                       '/doctor/chats', '/doctor/qna/questions', '/doctor/articles?limit=20&offset=0', '/notifications', '/doctor/profile/photo'],
            'peer': ['/peer/profile', '/peer/requests', '/peer/qna/questions?status=OPEN', '/peer/qna/questions?status=ANSWERED', '/peer-chats', '/peer/referral-doctors', '/notifications', '/peer/profile/photo'],
        }.items():
            for path in paths:
                self.assertTrue(self.ok(who, 'GET', path), path)

    def test_a_booking_reaches_the_doctor_and_the_prescription_comes_back(self):
        slot = self.ok('patient', 'GET', '/doctors/doctor-grace/slots')[0]
        booked = self.ok('patient', 'POST', '/appointments/book', {'doctor_id': 'doctor-grace', 'slot_id': slot['id'], 'modality': 'VIDEO', 'chief_complaint': 'A question'})
        visit = booked['appointment_id']
        self.assertEqual(call('patient', 'POST', '/appointments/book', {'doctor_id': 'doctor-grace', 'slot_id': slot['id'], 'modality': 'VIDEO'}), (409, 'SLOT_TAKEN'))
        seen = [a for a in self.ok('doctor', 'GET', '/doctor/appointments?view=all') if a['id'] == visit]
        self.assertEqual((seen[0]['patient_display_name'], seen[0]['chief_complaint']), ('Amina Wanjiru', 'A question'))
        self.assertEqual(self.ok('doctor', 'GET', '/notifications')[0]['notification_type'], 'BOOKING_CONFIRMED')
        # Not open yet: neither side can join, and no prescription.
        self.assertEqual(call('doctor', 'POST', f'/consultations/{visit}/rtc-token')[0], 409)
        photo = base64.b64encode(b'page').decode()
        self.assertEqual(call('doctor', 'POST', f'/consultations/{visit}/prescription', {'base64_photo': photo})[0], 409)

        first = self.ok('patient', 'GET', '/patients/me/appointments?status=upcoming')[0]
        self.assertTrue(first['join']['eligible'], 'the first visit is always ready to open')
        self.ok('patient', 'POST', f"/consultations/{first['id']}/rtc-token")
        self.ok('doctor', 'POST', f"/consultations/{first['id']}/end-call")
        self.assertEqual(call('doctor', 'POST', f"/consultations/{first['id']}/complete", {'outcome': 'COMPLETED_WITH_RX'})[0], 422)
        self.ok('doctor', 'POST', f"/consultations/{first['id']}/prescription", {'base64_photo': photo, 'doctor_notes': 'After meals'})
        self.ok('doctor', 'POST', f"/consultations/{first['id']}/complete", {'outcome': 'COMPLETED_WITH_RX'})
        page = [d for d in self.ok('patient', 'GET', '/patients/me/documents') if d['appointment_id'] == first['id'] and d['kind'] == 'PRESCRIPTION'][0]
        link = self.ok('patient', 'GET', f"/appointments/{first['id']}/documents/{page['id']}")['download_url']
        self.assertEqual(self.ok('patient', 'GET', link.removeprefix('/api/v1')), b'page')
        self.assertEqual(self.ok('patient', 'GET', '/notifications')[0]['notification_type'], 'PRESCRIPTION_AVAILABLE')

    def test_chat_crosses_between_the_apps_and_others_answer_by_themselves(self):
        visit = self.ok('patient', 'GET', '/patients/me/appointments?status=upcoming')[0]
        chat = self.ok('patient', 'GET', f"/appointments/{visit['id']}/conversation")['id']
        self.ok('patient', 'POST', f'/chat/{chat}/messages', {'content': 'See you soon'})
        last = self.ok('doctor', 'GET', f'/chat/{chat}/messages')[-1]
        self.assertEqual((last['content'], last['sender_id']), ('See you soon', demo.AMINA))
        peter = [c for c in self.ok('doctor', 'GET', '/doctor/chats') if c['patient_display_name'] == 'Peter Kamau'][0]
        self.ok('doctor', 'POST', f"/chat/{peter['id']}/messages", {'content': 'After 3 months'})
        self.assertEqual(self.ok('doctor', 'GET', f"/chat/{peter['id']}/messages")[-1]['sender_id'], 'user-peter')

    def test_peer_support_from_request_to_referral(self):
        mine = [r for r in self.ok('patient', 'GET', '/peer-requests') if r['status'] == 'PENDING'][0]
        self.ok('peer', 'POST', f"/peer/requests/{mine['id']}/accept", {})
        chat = [c for c in self.ok('patient', 'GET', '/peer-chats') if c['request_id'] == mine['id']][0]
        self.assertEqual(chat['counterpart_name'], 'Joy Atieno')
        self.ok('peer', 'POST', f"/peer-chats/{chat['id']}/messages", {'content': 'Hello Amina'})
        self.ok('peer', 'POST', f"/peer-chats/{chat['id']}/referrals", {'doctor_id': 'doctor-grace', 'reason': 'A check-up'})
        self.assertEqual(self.ok('patient', 'GET', f"/peer-chats/{chat['id']}/messages")[-1]['referral']['doctor_name'], 'Dr. Grace Otieno')

    def test_an_answer_reaches_the_patient_and_a_quiz_can_be_played(self):
        asked = self.ok('patient', 'POST', '/patients/me/qna/questions', {'question_text': 'Is testing free?', 'category': 'HIV Testing'})
        self.ok('doctor', 'POST', f"/doctor/qna/questions/{asked['id']}/answers", {'answer_text': 'Often, yes.'})
        self.assertEqual(self.ok('patient', 'GET', '/patients/me/qna/questions')[0]['answer_text'], 'Often, yes.')
        quiz = self.ok('patient', 'GET', '/articles?kind=quiz')[0]
        q = self.ok('patient', 'GET', f"/articles/{quiz['id']}/quiz")
        checks = [self.ok('patient', 'POST', f"/articles/{quiz['id']}/quiz/check", {'revision_id': q['revision_id'], 'question_id': q['questions'][0]['id'],
                                                                                 'selected_option_id': o['id']})['correct'] for o in q['questions'][0]['options']]
        self.assertEqual(sorted(checks), [False, True])

    def test_a_question_reaches_only_the_people_it_was_sent_to(self):
        mine = '/patients/me/qna/questions'
        for who, channel, other, name in (('peer', 'PEER', 'doctor', 'answering_peer'), ('doctor', 'DOCTOR', 'peer', 'answering_doctor')):
            asked = self.ok('patient', 'POST', mine, {'question_text': f'Hello {who}?', 'category': 'ART', 'channel': channel})
            self.assertIn(asked['id'], [x['id'] for x in self.ok(who, 'GET', f'/{who}/qna/questions?status=OPEN')])
            self.assertNotIn(asked['id'], [x['id'] for x in self.ok(other, 'GET', f'/{other}/qna/questions')])
            self.assertEqual(call(other, 'POST', f"/{other}/qna/questions/{asked['id']}/answers", {'answer_text': 'No'})[0], 404)
            self.ok(who, 'POST', f"/{who}/qna/questions/{asked['id']}/answers", {'answer_text': 'Hello!'})
            self.assertEqual(call(who, 'POST', f"/{who}/qna/questions/{asked['id']}/answers", {'answer_text': 'Again'})[0], 409)
            seen = self.ok('patient', 'GET', f'{mine}?channel={channel}')[0]
            self.assertEqual((seen['id'], seen['answer_text'], seen['channel']), (asked['id'], 'Hello!', channel))
            self.assertTrue(seen[name])
            self.assertNotIn(asked['id'], [x['id'] for x in self.ok('patient', 'GET', f"{mine}?channel={'DOCTOR' if channel == 'PEER' else 'PEER'}")])

    def test_sign_in_takes_anyone_and_a_stranger_gets_nothing(self):
        for role, email in (('DOCTOR', 'grace@example.test'), ('PEER', 'peer@example.test')):
            step = self.ok(None, 'POST', '/auth/care/login', {'email': email, 'password': 'x'})
            self.assertEqual(self.ok(None, 'POST', '/auth/care/verify-otp', {**step, 'otp_code': '123456'})['user']['role'], role)
        self.assertEqual(self.ok(None, 'POST', '/auth/refresh', {'refresh_token': WHO['patient']['refresh_token']})['user']['id'], demo.AMINA)
        self.assertEqual(call(None, 'GET', '/patients/me')[0], 401)

    def test_the_scene_stays_ready_as_time_passes(self):
        real = demo.now
        try:
            demo.now = lambda: real() + demo.mins(300)
            first = self.ok('patient', 'GET', '/patients/me/appointments?status=upcoming')[0]
            self.assertTrue(first['join']['eligible'])
            self.assertTrue(self.ok('patient', 'GET', '/doctors/doctor-grace/slots'))
        finally:
            demo.now = real


if __name__ == '__main__':
    unittest.main()
