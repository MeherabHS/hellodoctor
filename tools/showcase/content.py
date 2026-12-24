# Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.
"""Reading, quizzes and places for the showcase (see demo_server.py).

The health texts are short, general and follow the answers already in the
Doctor app. The places are invented: no real clinic, address or number.
"""

ARTICLES = [
    {'topic': 'HIV_BASICS', 'label': 'HIV basics', 'label_sw': 'Misingi ya VVU', 'title': 'What HIV is, in simple words',
     'summary': 'How HIV affects the body, how it is passed on, and why testing helps.',
     'title_sw': 'VVU ni nini, kwa maneno rahisi',
     'body': 'HIV is a virus that weakens the body\'s defences against illness.\n\nIt is passed on through unprotected sex, shared needles, and from mother to baby without treatment. It is not passed on by hugging, sharing food, or using the same toilet.\n\nThere is no cure yet, but treatment works very well. People who start early and keep taking their medicine can live long, healthy lives.\n\nA test is the only way to know your status. Testing is private, and support is available whatever the result.',
     'body_sw': 'VVU ni virusi vinavyodhoofisha kinga ya mwili dhidi ya magonjwa.\n\nHuambukizwa kupitia ngono bila kinga, kushiriki sindano, na kutoka kwa mama kwenda kwa mtoto bila matibabu. Hauambukizwi kwa kukumbatiana, kushiriki chakula au kutumia choo kimoja.\n\nBado hakuna tiba ya kuponya, lakini matibabu yanafanya kazi vizuri sana. Kupima ndiyo njia pekee ya kujua hali yako.'},
    {'topic': 'HIV_BASICS', 'label': 'HIV basics', 'title': 'Undetectable: what it means for you', 'doctor': True,
     'summary': 'When treatment lowers HIV so far that a test cannot find it.',
     'body': 'Treatment can lower the amount of HIV in the blood until a normal test cannot find it. This is called undetectable.\n\nA person who keeps an undetectable level does not pass HIV on through sex.\n\nIt usually takes a few months of daily treatment to get there, and a blood test confirms it. Keep taking your medicine and going for check-ups, because the level can rise again if treatment stops.'},
    {'topic': 'PREP', 'label': 'PrEP', 'title': 'Starting PrEP: what to expect', 'doctor': True,
     'summary': 'Who PrEP is for, the test you need first, and how the first weeks feel.',
     'body': 'PrEP is medicine that people who do not have HIV take to prevent it.\n\nBefore you start, you need an HIV test. While you use PrEP you test regularly, usually every 3 months.\n\nProtection takes several days of daily tablets to build up, so use condoms until your clinic says you are covered.\n\nSome people feel mild nausea or tiredness in the first weeks. This usually passes. Talk to a provider before you stop or restart.'},
    {'topic': 'PREP', 'label': 'PrEP', 'title': 'PEP: help within 72 hours',
     'summary': 'What to do straight away if you think you were exposed to HIV.',
     'body': 'If you think you were exposed to HIV in the last 72 hours, go to a clinic or hospital now and ask for PEP.\n\nIt works best when started as soon as possible, and is taken every day for 28 days.\n\nYou will need an HIV test before and after. If you may be exposed often, ask about PrEP.'},
    {'topic': 'CONDOMS', 'label': 'Condoms', 'title': 'Using a condom correctly',
     'summary': 'Simple steps that make condoms work better.',
     'body': 'Check the date and that the packet is not torn.\n\nPut the condom on before any contact, and leave a little space at the tip.\n\nUse water-based lubricant. Oils can damage latex.\n\nUse a new condom every time. Condoms help prevent HIV, other infections and pregnancy.'},
    {'topic': 'SRH', 'label': 'Sexual & reproductive health', 'title': 'Choosing a contraceptive that suits you', 'doctor': True,
     'summary': 'Questions to ask yourself and your provider.',
     'body': 'There is no single best method. The right one fits your body, your plans and your daily life.\n\nThink about how often you want to remember it, whether you may want children soon, and any health conditions you have.\n\nMost methods do not protect against HIV or other infections, so condoms still matter. A provider can explain the choices in private.'},
    {'topic': 'STIGMA_DISCLOSURE', 'label': 'Stigma & disclosure', 'title': 'Telling someone about your status',
     'summary': 'You choose who, when and how.',
     'body': 'You do not have to tell everyone. Start with one person you trust.\n\nChoose a calm, private moment. It can help to practise the first sentence.\n\nGive them time, and share a simple fact or two, because many people have heard things that are not true.\n\nA Peer Navigator can help you prepare.'},
    {'topic': 'HEALTHY_RELATIONSHIPS', 'label': 'Healthy relationships', 'title': 'Talking to your partner about testing',
     'summary': 'Ways to start the conversation and go together.',
     'body': 'Testing together shows care for each other.\n\nYou could say: "I want us both to be healthy. Shall we go for a test together?"\n\nListen as much as you talk. If your partner is not ready, you can still go on your own.\n\nIf you ever feel unsafe, tell someone you trust or ask for help in the app.'},
]

# Public videos by health organisations, checked on 2026-12-24. They open in
# YouTube, so they are the one thing here that needs the internet.
VIDEOS = [
    {'topic': 'HIV_BASICS', 'label': 'HIV basics', 'title': 'Know your HIV status', 'by': 'CDC', 'id': 'kmm4gUN-B34'},
    {'topic': 'HIV_BASICS', 'label': 'HIV basics', 'title': 'Types of HIV tests', 'by': 'CDC', 'id': 'dfYCXnVIwAg'},
    {'topic': 'PREP', 'label': 'PrEP', 'title': 'PrEP: preventing HIV', 'by': 'CDC', 'id': 'btRgXE5mFFA'},
    {'topic': 'PREP', 'label': 'PrEP', 'title': 'How does PrEP prevent HIV?', 'by': 'CATIE', 'id': 'pWASFjAsHAc'},
    {'topic': 'HIV_BASICS', 'label': 'HIV basics', 'title': 'Reasons to get tested', 'by': 'CDC', 'id': 'wGbDmXBaQLs'},
]

QUIZZES = [
    {'topic': 'HIV_BASICS', 'label': 'HIV basics', 'title': 'HIV: fact or myth?', 'intro': 'Five quick questions about HIV.', 'questions': [
        ('Can you get HIV from hugging someone?', ['Yes', 'No'], 1, 'HIV is not passed on by hugging, sharing food or using the same toilet.'),
        ('What is the only way to know your HIV status?', ['How you feel', 'A test', 'How you look'], 1, 'Many people feel well for years. Only a test can tell.'),
        ('What does undetectable mean?', ['HIV is cured', 'The test cannot find HIV in the blood', 'You can stop treatment'], 1, 'Treatment has lowered HIV so far that a normal test cannot find it. Treatment continues.'),
        ('Is there treatment for HIV?', ['Yes', 'No'], 0, 'Treatment works very well when it is taken every day.'),
        ('How soon should PEP be started after a possible exposure?', ['Within 72 hours', 'After a week', 'After a month'], 0, 'As soon as possible, and no later than 72 hours.')]},
    {'topic': 'PREP', 'label': 'PrEP', 'title': 'How much do you know about PrEP?', 'intro': 'Three questions about preventing HIV.', 'questions': [
        ('Who is PrEP for?', ['People who have HIV', 'People who do not have HIV'], 1, 'PrEP helps people who do not have HIV to stay that way.'),
        ('Does PrEP prevent pregnancy?', ['Yes', 'No'], 1, 'Condoms or another method are still needed to prevent pregnancy.'),
        ('What do you need before starting PrEP?', ['An HIV test', 'Nothing', 'An X-ray'], 0, 'You test first, and then regularly while you use it.')]},
]


def _service(code, en, sw, icon):
    return {'code': code, 'name_en': en, 'name_sw': sw, 'icon_key': icon}


TESTING = _service('TESTING', 'HIV testing', 'Upimaji wa VVU', 'testing')
PREP = _service('PREP', 'PrEP', 'PrEP', 'prep')
ART = _service('ART', 'HIV treatment', 'Matibabu ya VVU', 'art')
COUNSELLING = _service('COUNSELLING', 'Counselling', 'Ushauri nasaha', 'counselling')

PLACES = [
    {'name': 'Umoja Youth Clinic', 'county': 'Nairobi', 'location_text': 'Eastlands, Nairobi', 'contact_phone': '+254700000201', 'youth_friendly': True,
     'hours': '08:00-18:00', 'services': [TESTING, PREP, ART, COUNSELLING], 'description': 'A friendly clinic for young people. Walk in or book ahead.'},
    {'name': 'Lakeside Wellness Centre', 'county': 'Kisumu', 'location_text': 'Milimani, Kisumu', 'contact_phone': '+254700000202', 'youth_friendly': True,
     'hours': '07:30-20:00', 'sunday': True, 'services': [TESTING, PREP, COUNSELLING], 'description': 'Open late, with private counselling rooms.'},
    {'name': 'Pwani Community Hospital', 'county': 'Mombasa', 'location_text': 'Nyali, Mombasa', 'contact_phone': '+254700000203', 'youth_friendly': False,
     'hours': '24', 'services': [TESTING, ART], 'description': 'Emergency care at any hour, and an HIV clinic on weekdays.'},
    {'name': 'Nyota Health Centre', 'county': 'Nakuru', 'location_text': 'Section 58, Nakuru', 'contact_phone': '+254700000204', 'youth_friendly': True,
     'hours': '08:00-17:00', 'services': [TESTING, PREP], 'description': 'Testing and PrEP, with short waiting times.'},
    {'name': 'Mlima Medical Centre', 'county': 'Nyeri', 'location_text': 'Town centre, Nyeri', 'contact_phone': '+254700000205', 'youth_friendly': False,
     'hours': '08:00-16:30', 'services': [ART, COUNSELLING], 'description': 'HIV treatment and support groups.'},
]
