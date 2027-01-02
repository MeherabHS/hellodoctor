// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

'use client';
import {useState} from 'react';
import {LanguageSwitch, tr, useT} from '@/lib/i18n';
import type {AdminMe} from '@/lib/profileApi';
import {BlogManager} from '@/components/blogs/BlogManager';
import {TopicsPage} from '@/components/blogs/CategoryManager';
import {QuizManager} from '@/components/blogs/QuizManager';
import {VideoManager} from '@/components/blogs/VideoManager';
import {FacilityManager} from '@/components/facilities/FacilityManager';
import {useAdminNavigation} from '@/components/navigation/NavigationGuard';
import {ResultsDashboard} from '@/components/operations/ResultsDashboard';
import {AdminProfilePage} from '@/components/team/AdminProfilePage';
import {TableLabels} from '@/components/ui/TableLabels';
import {AdminSidebar, CONTENT_ADMIN_GROUPS, type AdminPageId} from './AdminSidebar';
import {ScreenGuard} from './ScreenGuard';
import {SessionTime} from './SessionTime';
import {StepUpDialog, StepUpTimer} from './StepUpDialog';
import {TopBar, useMyPhoto} from './TopBar';
import {ThemeSwitch} from './ThemeSwitch';

/**
 * All a Content Admin sees (product owner, 2026-12-28): the number cards and
 * the content pages. It asks for nothing else, and the server would refuse it
 * (backend abac.rs), so this page is not what keeps people's records closed.
 */
export function ContentAdminPortal({me}: {me: AdminMe}) {
  useT(); // re-render this screen when the language changes
  const [active, setActive] = useState<AdminPageId>('command');
  const [menuOpen, setMenuOpen] = useState(false);
  const [photo, reloadPhoto] = useMyPhoto();
  const {requestNavigation} = useAdminNavigation();
  const go = (page: AdminPageId) => {
    setMenuOpen(false);
    if (page !== active) requestNavigation(() => setActive(page));
  };
  return (
    <div id="adminPortalShell" className="admin-portal-shell admin-view-only">
      <StepUpDialog /><StepUpTimer /><SessionTime />
      <AdminSidebar active={active} onNavigate={go} menuOpen={menuOpen} onCloseMenu={() => setMenuOpen(false)} footer={<><LanguageSwitch /><ThemeSwitch /></>} only={CONTENT_ADMIN_GROUPS} />
      <div className="admin-main-wrapper" id="adminMain">
        <TableLabels />
        <TopBar active={active} title={tr('profile.title')} me={me} photo={photo} menuOpen={menuOpen} onOpenMenu={() => setMenuOpen(true)} onOpenProfile={() => go('profile')} />
        <main className="admin-content-area">
          <div className="admin-page-view active" id={`adminPage_${active}`}>
            {active === 'command' && <ResultsDashboard cardsOnly />}
            {active === 'blogs' && <BlogManager />}
            {active === 'videos' && <VideoManager />}
            {active === 'quizzes' && <QuizManager />}
            {active === 'topics' && <TopicsPage />}
            {active === 'facilities' && <FacilityManager />}
            {active === 'profile' && <AdminProfilePage email={me.email} photo={photo} onPhotoChanged={reloadPhoto} />}
          </div>
        </main>
        <ScreenGuard who={me.email ?? me.phone} />
      </div>
    </div>
  );
}
