#!/usr/bin/env python3
"""The invented people of the rehearsals in this folder, through the server's real API.

  people.py STATE arrive                Ada and Ben sign up; Ada books and adds a document
  people.py STATE change                an Admin erases Ben; Carol signs up
  people.py STATE join NAME            NAME signs up, books and adds a document
  people.py STATE present NAME...       each signs in and gets back exactly their own pictures
  people.py STATE signed-in NAME...     as present, with the sign-in they had
  people.py STATE refused CODE NAME...  the server answers each sign-in with CODE
  people.py STATE guess COUNT NAME      COUNT wrong passwords for NAME

STATE is a file with what each person had on the old server, and their sign-in. Development
sign-in codes and standard library only."""
import base64
import hashlib
import json
import struct
import sys
import urllib.error
import urllib.request
import uuid
import zlib

SERVER = "http://127.0.0.1:18080"
PASSWORD = "Rehearsal-Pass-2026!"
DOCTOR = "da000001-0000-0000-0000-000000000001"  # invented too: src/seed.rs


def call(method, path, token=None, body=None):
    headers = {"Content-Type": "application/json", "Idempotency-Key": str(uuid.uuid4())}
    if token:
        headers["Authorization"] = "Bearer " + token
    data = None if body is None else json.dumps(body).encode()
    request = urllib.request.Request(SERVER + path, data=data, method=method, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=30) as answer:
            return answer.status, answer.read()
    except urllib.error.HTTPError as error:
        return error.code, error.read()


def api(method, path, token=None, body=None):
    status, raw = call(method, "/api/v1/" + path, token, body)
    if status not in (200, 201):
        sys.exit(f"{method} {path} answered {status}: {raw[:300]!r}")
    return json.loads(raw)["data"]


def picture(shade):
    """A small picture, a different one for each shade."""
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    rows = (b"\0" + bytes([shade, 90, 160]) * 64) * 64
    png = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 64, 64, 8, 2, 0, 0, 0))
           + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))
    return {"mime_type": "image/png", "base64_content": base64.b64encode(png).decode()}


def email(name):
    return f"{name}.rehearsal@example.test"


def sign_up(name, phone):
    start = api("POST", "auth/patient/register", body={
        "full_name": f"{name.title()} Rehearsal", "date_of_birth": "1990-05-01", "gender": "FEMALE",
        "residential_address": "Kilimani, Nairobi", "email": email(name),
        "phone_number": phone, "password": PASSWORD})
    documents = [{"type": d["document_type"], "version": d["version"]}
                 for d in api("GET", "legal/documents") if d["document_type"].startswith("PATIENT_")]
    return api("POST", "auth/patient/verify-otp", body={
        "challenge_token": start["challenge_token"], "otp_code": start["debug_otp_code"],
        "accepted_documents": documents})["access_token"]


def sign_in(name):
    start = api("POST", "auth/patient/login", body={"email": email(name), "password": PASSWORD})
    return api("POST", "auth/patient/verify-otp", body={
        "challenge_token": start["challenge_token"], "otp_code": start["debug_otp_code"]})["access_token"]


def belongings(token, person):
    """What the server gives this person back: name, photo and document."""
    status, photo = call("GET", "/api/v1/patients/me/photo", token)
    if status != 200:
        sys.exit(f"the photo answered {status}: {photo[:300]!r}")
    found = {"name": api("GET", "patients/me", token)["full_name"],
             "photo": hashlib.sha256(photo).hexdigest()}
    if "appointment" in person:
        link = api("GET", f"appointments/{person['appointment']}/documents/{person['document']}", token)
        status, document = call("GET", link["download_url"])
        if status != 200:
            sys.exit(f"the document answered {status}: {document[:300]!r}")
        found["document"] = hashlib.sha256(document).hexdigest()
    return found


def arrive(people, name, phone, shade, books=False):
    token = sign_up(name, phone)
    api("POST", "patients/me/photo", token, picture(shade))
    person = {"profile": api("GET", "patients/me", token)["id"]}
    if books:
        slot = api("GET", f"doctors/{DOCTOR}/slots", token)[0]["id"]
        booked = api("POST", "appointments/book", token, {
            "doctor_id": DOCTOR, "slot_id": slot, "modality": "VIDEO", "chief_complaint": "Rehearsal"})
        person["appointment"] = booked["appointment_id"]
        path = f"appointments/{person['appointment']}/prescriptions"
        api("POST", path, token, {"files": [picture(shade + 1)]})
        person["document"] = api("GET", path, token)["documents"][0]["id"]
    person["had"], person["token"] = belongings(token, person), token
    people[name] = person


def erase(profile):
    password = "AdminPass123!"
    start = api("POST", "auth/admin/login", body={"email": "admin@hellodoctor.health", "password": password})
    token = api("POST", "auth/admin/verify-otp", body={
        "session_token": start["session_token"], "otp_code": start["debug_otp_code"]})["access_token"]
    api("POST", f"admin/patients/{profile}/data-rights/erase", token,
        {"reason": "Rehearsal", "current_password": password})


state, step, names = sys.argv[1], sys.argv[2], sys.argv[3:]
if step == "arrive":
    people = {}
    arrive(people, "ada", "+254711000201", 10, books=True)
    arrive(people, "ben", "+254711000202", 60)
    json.dump(people, open(state, "w"))
elif step == "change":
    people = json.load(open(state))
    erase(people["ben"]["profile"])
    arrive(people, "carol", "+254711000203", 110)
    json.dump(people, open(state, "w"))
elif step == "join":
    people = json.load(open(state))
    arrive(people, names[0], f"+2547110003{len(people):02}", 120 + 10 * len(people), books=True)
    json.dump(people, open(state, "w"))
elif step in ("present", "signed-in"):
    people = json.load(open(state))
    for name in names:
        if step == "present":
            people[name]["token"] = sign_in(name)
        found = belongings(people[name]["token"], people[name])
        if found != people[name]["had"]:
            sys.exit(f"{name} had {people[name]['had']} and now gets {found}")
        print(f"{name}: signed in; name, photo{' and document' if 'document' in found else ''} as before")
    json.dump(people, open(state, "w"))
elif step == "guess":
    for n in range(int(names[0])):
        status, raw = call("POST", "/api/v1/auth/patient/login", None, {"email": email(names[1]), "password": f"Wrong-{n}"})
        if status != 401:
            sys.exit(f"{names[1]}: a wrong password was answered {status}: {raw[:300]!r}")
        print(f"{names[1]}: wrong password")
elif step == "refused":
    for name in names[1:]:
        status, raw = call("POST", "/api/v1/auth/patient/login", None, {"email": email(name), "password": PASSWORD})
        if status != int(names[0]):
            sys.exit(f"{name}: expected {names[0]}, but the server answered {status}: {raw[:300]!r}")
        # 429 is the answer of every limit; here it has to be the pause after wrong passwords.
        if status == 429 and json.loads(raw)["error"]["code"] != "ACCOUNT_LOCKED":
            sys.exit(f"{name}: refused, but not for the wrong passwords: {raw[:300]!r}")
        print(f"{name}: refused ({status})")
else:
    sys.exit(__doc__)
