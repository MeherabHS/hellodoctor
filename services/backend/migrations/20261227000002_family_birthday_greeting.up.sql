-- The birthday wish for a family member goes to the guardian's account and said
-- only "Happy Birthday!", so it read as the guardian's own (product owner,
-- 2026-12-27). It now names the family member.
INSERT INTO notification_templates (template_key, locale, category, notification_type, title_template, body_template) VALUES
 ('family_birthday_greeting', 'en', 'ENGAGEMENT', 'BIRTHDAY_GREETING', 'Happy birthday to {name}!', 'Happy birthday to {name} from everyone at AfyaMkononi! We wish {name} good health in the year ahead.'),
 ('family_birthday_greeting', 'sw', 'ENGAGEMENT', 'BIRTHDAY_GREETING', 'Heri ya kuzaliwa kwa {name}!', 'Heri ya kuzaliwa kwa {name} kutoka kwa familia ya AfyaMkononi! Tunamtakia {name} afya njema mwaka huu.');
