# Programme indicators of the Admin dashboard

Agreed on 2027-01-02. This is the reference sheet of every figure under
"Programme results": what is counted, what it is divided by, and which period
it belongs to. The counting itself is in migration
`20270102000002_…` (`fn_admin_programme_results`, `fn_admin_programme_months`)
and `services/backend/src/api/v1/programme_handlers.rs`. Change a definition
here and there together, or not at all.

## Rules for all figures

- **One outcome per visit.** A visit is held, missed, cancelled, unanswered or
  open, never two of them, so the groups always add up to all visits.
- **One person is one person.** People are counted once, however many visits
  they had and whether they saw a doctor, a Peer Navigator or both.
- **The period is the planned start of the visit**, in whole Kenyan days. New
  patients and referrals belong to the day they were made.
- **Compared with** as many days right before, up to the same time of day.
  "All time" has nothing to compare with.
- **The county is the patient's**, chosen at sign-up (Kisumu or Nairobi). A
  family member counts where the account's owner lives. "Not chosen yet" is
  shown as its own group, never left out silently.
- **Not counted:** bookings that were never finished, and the test accounts of
  the app store's reviewers.
- **No percentage of fewer than 10.** 1 of 1 would read "100 %".
- **No patient in any figure:** no name, no number, no condition. Peer
  Navigators are staff and are named.

## The six results

| Result | Counted | Divided by |
|---|---|---|
| People reached | Different people with at least one visit held in the period | – |
| New patients | Accounts made in the period | – |
| Visits held | Visits with a doctor or a Peer Navigator that took place | – |
| Attendance | Visits held | Visits held + visits missed |
| Referrals that led to a visit | Referrals after which the patient had a visit with that doctor, booked within 30 days | All referrals of the period |
| People who came back | People reached who had an earlier visit held, on an earlier day than their last one in the period | People reached |
| Waiting time | Median time from booking to the planned start, of visits held | – |

## When a visit counts as what

| Outcome | Visit with a doctor | Session with a Peer Navigator |
|---|---|---|
| Held | Completed, ended early or disputed. Also when both really took part (both joined the call, or both wrote) and nobody marked it as completed | Completed. Also when the call began, or both wrote, and nobody marked it as completed |
| Missed | The time is over and it did not take place | The same |
| Cancelled | Cancelled, or paid back before it took place | Cancelled |
| Unanswered | – | Declined, or not answered before its start |
| Open | Still to come, or going on now | The same |

Cancelled and unanswered visits are not part of the attendance: nobody was
expected to come.

## Referrals

The doctor is never told who referred a patient. The figure only compares two
facts: the referral, and a visit of that patient with that doctor booked
within 30 days of it.

- A referral is *held*, *booked* or *no visit yet*, in this order.
- Referrals made less than 30 days ago still have time. They are counted as
  "no visit yet" and shown separately, because the success of a recent period
  can still rise.
- "See all peers" adds up to the same totals.

## Age and sex

- The age is the one on the day of the first visit held in the period. The
  bands are 0–17, 18–19, 20–24, 25–29 and 30 or older.
- A group of fewer than **11** people is not shown. One more group is hidden
  with it whenever the hidden number could be worked out from the totals, the
  other county or the other tables of the same period.
- After an account is erased, neither age nor sex is known.

## Months

People reached, visits held and new patients of each Kenyan month. Somebody
who came in two months is counted in both, so the months do not add up to
"People reached" of the whole period.

## How fresh a figure is

Every figure is counted once and shown to every Admin (`shared_answers.rs`).
It is kept for at most 60 seconds, and the page says when it was counted. The
lists and "right now" show an approval or another change by an Admin at once.

An Admin who goes back to a county or a period within 5 minutes sees the same
count again, without a question to the server: the browser keeps it in memory.
It is dropped by anything this Admin changes, a new day in Kenya, reloading the
page and signing out.

## What the figures cannot say

- Nobody's HIV status, test results or use of PrEP: the system does not record
  them, and Admins never see a patient's conditions.
- How many people a target group has. A share of the population needs a number
  from outside the system.
- Whether a visit helped: that needs an evaluation, not a dashboard.

## Practice followed

| Rule here | Where it comes from |
|---|---|
| Each indicator has a written numerator, denominator and period | [PEPFAR MER indicator reference guide 2.4](https://files.simpler.grants.gov/opportunities/12b927ff-e0f0-4a00-a403-99cf8c7f44ea/attachments/4b2ac153-39a8-46f4-8867-1e1d9ca14eb6/Attachment_E_Summary_PEPFAR-MER-Indicator-Reference-Guide-Version-2.4-FY20.pdf), [UNAIDS indicator registry](https://indicatorregistry.unaids.org/node/1171) |
| Fewer than 11 people are not shown | [CMS cell suppression policy](https://www.hhs.gov/guidance/document/cms-cell-suppression-policy) |
| A second group is hidden when the first could be worked out | [CalHHS data de-identification guidelines](https://kb.data.chhs.ca.gov/ddg/4.-statistical-de-identification/4.4-statistical-masking) |
| No percentages of very small numbers | [Oregon Health Authority, small numbers](https://www.oregon.gov/oha/HPA/ANALYTICS/Documents/HASmallNumberReportingGuidelines_External.pdf) |
| Missed visits are followed as a figure of their own | [NHS England on missed appointments](https://www.england.nhs.uk/long-read/reducing-did-not-attends-dnas-in-outpatient-services/) |

The limits of 10 and of 30 days, and leaving cancelled visits out of the
attendance, are decisions of this programme. None of the sources above
prescribes them.

## Files

PDF, Excel, CSV and JSON are made in the Admin's browser from the results
already on the screen; only the months and the peers' names are read for them,
in one request each. All hold the same tables, and also what goes on right now
in both counties. The PDF starts with the six results, adds a sum under the
visits, the counties and the referrals, and gives the peers without a referral
one line together; the other files name every peer. No file names a patient. A
Content Admin gets no files.
