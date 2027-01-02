import type {ProgrammeMonth,ProgrammeResults,ResultCounts} from '../src/lib/api';

/** What the server counts for 30 days: every total is the sum of its parts. */
const now:ResultCounts={
  reached:172,by_doctor:84,by_peer:106,by_both:18,came_back:60,first_time:112,came_back_rate:35,new_patients:41,
  visits:{doctor:{held:159,open:2,cancelled:24,unanswered:0,missed:26,all:211},peer:{held:88,open:0,cancelled:5,unanswered:3,missed:4,all:100}},
  held:247,missed:30,attendance:89,
  referrals:43,referrals_held:20,referrals_open:2,referrals_not:21,referrals_has_time:9,referral_rate:47,
  wait_hours:42.3,wait_doctor:49,wait_peer:3.2,
};
export const counted={counted_at:'2027-01-02T05:58:10Z',now,before:{...now,reached:150,new_patients:41,held:250,wait_hours:50.3}};
export const results:ProgrammeResults={...counted,
  counties:[{county:'Kisumu',reached:100,new_patients:20,held:140,missed:20,attendance:88},{county:'Nairobi',reached:70,new_patients:21,held:104,missed:10,attendance:91},{county:null,reached:2,new_patients:0,held:3,missed:0,attendance:null}],
  ages:{bands:[{band:'18-19',female:null,male:null},{band:'20-24',female:60,male:41},{band:'25-29',female:30,male:22}],other:0,small_groups:19,fewer_than:11,total:172},
  months:[{month:'2027-01',so_far:true,reached:12,held:14,new_patients:3},{month:'2026-12',so_far:false,reached:165,held:230,new_patients:38}],
  peers:{all:150,without:137,top:[{id:'p1',peer_name:'Grace Wanjiku',county:'Kisumu',referrals:12,held:8,open:1,not:3},{id:'p2',peer_name:'Brian Otieno',county:'Nairobi',referrals:6,held:3,open:0,not:3}],
    others:{count:148,referrals:25,held:9,open:1,not:15}},
};
export const months:ProgrammeMonth[]=[...results.months!,{month:'2026-11',so_far:false,reached:90,held:120,new_patients:77}];
