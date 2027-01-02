// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import type { DoctorHistoryItem } from '../../data/adminStore';
import { tr } from '@/lib/i18n';
import { backendDocToStoreItem } from '../../lib/adminProjection';
import { doctorFile, getDoctorDirectory } from '../../lib/api';
import { doctorsReport } from '../../lib/directoryPdf';
import { DIRECTORY_PAGE, useDirectory } from '../../lib/useDirectory';
import { LoadFailed, Pagination } from '../ui/afya';
import { DirectoryPdfButton } from './DirectoryPdfButton';
import type { DirectoryPdf } from './DirectoryPdfDialog';

/** People & Care → Doctors Directory. The header's search box writes into the page's own. */
export function DoctorsDirectory({ search, onSearch, onOpen, madeBy, round }: { search: string; onSearch: (text: string) => void; onOpen: (doctor: DoctorHistoryItem) => void; madeBy?: string | null; round?: number }) {
  const query = { q: search.trim() };
  const list = useDirectory(getDoctorDirectory, query, round);
  const doctors = list.people.map((doc, i) => backendDocToStoreItem(doc, list.offset + i));
  // The list is by name already, so the PDF has no other order to choose.
  const pdf: DirectoryPdf = {
    title: tr('ui.doctorsDirectory'), filters: [[tr('common.search'), search]],
    letters: () => doctorFile.letters(query),
    report: async (asked, filters) => doctorsReport((await doctorFile.people({ ...query, ...asked })).map(backendDocToStoreItem), filters),
  };

  return (
    <>
      <div className="afya-page-head">
        <div>
          <h2>{tr('ui.doctorsDirectory')}</h2>
          <p>{tr('ui.doctorsDirectorySubtitle')}</p>
        </div>
        <DirectoryPdfButton count={list.totals?.matching ?? 0} madeBy={madeBy} pdf={pdf} />
      </div>
      <div className="admin-card">
        <div className="admin-card-header" style={{ flexWrap: 'wrap', gap: '12px', alignItems: 'center' }}>
          <div>
            <div className="admin-card-title">{tr('ui.doctors')}</div>
            <div className="admin-card-subtitle">{tr('mix.allCount', { count: list.totals?.doctors ?? 0 })}</div>
          </div>
          <div style={{ position: 'relative', minWidth: '240px', maxWidth: '320px' }}>
            <input
              type="text"
              maxLength={150}
              aria-label={tr('ui.searchDoctorProfessionalRegistrationSpec')}
              placeholder={tr('ui.searchDoctorProfessionalRegistrationSpec')}
              value={search}
              onChange={(e) => onSearch(e.target.value)}
              style={{ width: '100%', padding: '7px 12px', border: '1px solid var(--afya-line)', borderRadius: '8px', fontSize: '11.5px', background: 'var(--afya-card)', color: 'inherit', outline: 'none' }}
            />
          </div>
        </div>
        {list.failed && <LoadFailed onRetry={list.retry}>{tr('ui.doctorsCouldNotBeLoaded')}</LoadFailed>}
        <div style={{ overflowX: 'auto' }}>
          <table className="admin-table">
            <thead>
              <tr>
                <th>{tr('ui.doctor')}</th>
                <th>{tr('ui.kmpdcReg')}</th>
                <th>{tr('ui.videoVisits')}</th>
                <th>{tr('ui.chatSessions')}</th>
                <th>{tr('ui.actions')}</th>
              </tr>
            </thead>
            <tbody>
              {doctors.map((doc) => (
                <tr key={doc.key} className="admin-clickable-row" onClick={() => onOpen(doc)}>
                  <td>
                    <div style={{ display: 'flex', alignItems: 'center', gap: '10px' }}>
                      <div style={{ width: '34px', height: '34px', borderRadius: '50%', background: doc.bgColor + '20', color: doc.bgColor, display: 'grid', placeItems: 'center', fontWeight: 800, fontSize: '12px', flexShrink: 0 }}>
                        {doc.avatar}
                      </div>
                      <div>
                        <strong style={{ color: 'var(--afya-ink)', fontSize: '13px' }}>{doc.name}</strong>
                        <div style={{ fontSize: '10.5px', color: 'var(--afya-muted)' }}>{doc.meta.split('•')[0]} • {doc.residence.split('(')[0]}</div>
                        <div style={{ fontSize: '11px', color: 'var(--afya-muted)', marginTop: '1px' }}>{doc.phone}</div>
                      </div>
                    </div>
                  </td>
                  <td><span className="badge badge-slate" style={{ fontWeight: 750 }}>{doc.registrationNumber}</span><div>{doc.professionalVerificationStatus}</div></td>
                  <td><b>{doc.kpiVisits}</b></td>
                  <td>{doc.kpiChats}</td>
                  <td>
                    <button className="admin-btn-sec" onClick={(e) => { e.stopPropagation(); onOpen(doc); }}>
                      {tr('ui.viewHistory')}
                    </button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <Pagination offset={list.offset} pageSize={DIRECTORY_PAGE} total={list.totals?.matching ?? 0} busy={list.busy} onChange={list.show} />
      </div>
    </>
  );
}
