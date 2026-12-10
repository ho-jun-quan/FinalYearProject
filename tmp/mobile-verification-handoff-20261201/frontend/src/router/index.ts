import { createRouter, createWebHistory, RouteRecordRaw } from 'vue-router';
import { useAuthStore } from '../stores/auth';
import { StaffRole } from '../types';

import AppLayout from '../layouts/AppLayout.vue';
import AuthLayout from '../layouts/AuthLayout.vue';

import LoginView from '../views/auth/LoginView.vue';
import RegisterView from '../views/auth/RegisterView.vue';
import VerifyEmailView from '../views/auth/VerifyEmailView.vue';
import VerifyCustomerEmailView from '../views/auth/VerifyCustomerEmailView.vue';

import AdminDashboardView from '../views/dashboard/AdminDashboardView.vue';
import ForemanDashboardView from '../views/dashboard/ForemanDashboardView.vue';
import MechanicDashboardView from '../views/dashboard/MechanicDashboardView.vue';

import AppointmentListView from '../views/appointments/AppointmentListView.vue';
import EmergencySosView from '../views/emergency/EmergencySosView.vue';
import WorkshopBaysView from '../views/bays/WorkshopBaysView.vue';
import ChecklistView from '../views/checklist/ChecklistView.vue';
import NotFoundView from '../views/NotFoundView.vue';

const routes: Array<RouteRecordRaw> = [
  // Auth routes under /auth
  {
    path: '/auth',
    component: AuthLayout,
    children: [
      {
        path: '',
        redirect: '/auth/login',
      },
      {
        path: 'login',
        name: 'Login',
        component: LoginView,
        meta: { guestOnly: true },
      },
      {
        path: 'register',
        name: 'Register',
        component: RegisterView,
        meta: { guestOnly: true },
      },
      {
        path: 'verify-email',
        name: 'VerifyEmail',
        component: VerifyEmailView,
        meta: { guestOnly: true },
      },
      {
        path: 'verify-customer-email',
        name: 'VerifyCustomerEmail',
        component: VerifyCustomerEmailView,
      },
    ],
  },

  // Aliases for root auth paths (/login -> /auth/login, /register -> /auth/register, /verify-email -> /auth/verify-email)
  {
    path: '/login',
    redirect: '/auth/login',
  },
  {
    path: '/register',
    redirect: '/auth/register',
  },
  {
    path: '/verify-email',
    redirect: '/auth/verify-email',
  },
  {
    path: '/verify-customer-email',
    redirect: '/auth/verify-customer-email',
  },

  // Protected App portal routes
  {
    path: '/',
    component: AppLayout,
    meta: { requiresAuth: true },
    children: [
      {
        path: '',
        name: 'RootRedirect',
        redirect: () => {
          const authStore = useAuthStore();
          if (authStore.user?.role === 'Admin') return '/dashboard/admin';
          if (authStore.user?.role === 'Foreman') return '/dashboard/foreman';
          if (authStore.user?.role === 'Mechanic') return '/dashboard/mechanic';
          return '/auth/login';
        },
      },
      {
        path: 'dashboard/admin',
        name: 'AdminDashboard',
        component: AdminDashboardView,
        meta: { roles: ['Admin'] as StaffRole[] },
      },
      {
        path: 'dashboard/foreman',
        name: 'ForemanDashboard',
        component: ForemanDashboardView,
        meta: { roles: ['Admin', 'Foreman'] as StaffRole[] },
      },
      {
        path: 'dashboard/mechanic',
        name: 'MechanicDashboard',
        component: MechanicDashboardView,
        meta: { roles: ['Admin', 'Foreman', 'Mechanic'] as StaffRole[] },
      },
      {
        path: 'appointments',
        name: 'Appointments',
        component: AppointmentListView,
        meta: { roles: ['Admin', 'Foreman', 'Mechanic'] as StaffRole[] },
      },
      {
        path: 'emergency',
        name: 'EmergencySOS',
        component: EmergencySosView,
        meta: { roles: ['Admin', 'Foreman'] as StaffRole[] },
      },
      {
        path: 'bays',
        name: 'WorkshopBays',
        component: WorkshopBaysView,
        meta: { roles: ['Admin', 'Foreman'] as StaffRole[] },
      },
      {
        path: 'checklists/:appointmentID',
        name: 'ChecklistDetail',
        component: ChecklistView,
        meta: { roles: ['Admin', 'Foreman', 'Mechanic'] as StaffRole[] },
      },
    ],
  },

  {
    path: '/:pathMatch(.*)*',
    name: 'NotFound',
    component: NotFoundView,
  },
];

const router = createRouter({
  history: createWebHistory(),
  routes,
});

// RBAC Global Navigation Guard (Vue Router 4 return-based)
router.beforeEach((to) => {
  const authStore = useAuthStore();
  const requiresAuth = to.matched.some((record) => record.meta.requiresAuth);
  const guestOnly = to.matched.some((record) => record.meta.guestOnly);

  if (requiresAuth && !authStore.isAuthenticated) {
    return { path: '/auth/login', query: to.fullPath !== '/' ? { redirect: to.fullPath } : undefined };
  }

  if (guestOnly && authStore.isAuthenticated) {
    if (authStore.user?.role === 'Admin') return '/dashboard/admin';
    if (authStore.user?.role === 'Foreman') return '/dashboard/foreman';
    return '/dashboard/mechanic';
  }

  const allowedRoles = to.meta.roles as StaffRole[] | undefined;
  if (requiresAuth && allowedRoles && authStore.user) {
    if (!allowedRoles.includes(authStore.user.role)) {
      if (authStore.user.role === 'Admin') return '/dashboard/admin';
      if (authStore.user.role === 'Foreman') return '/dashboard/foreman';
      if (authStore.user.role === 'Mechanic') return '/dashboard/mechanic';
      return '/auth/login';
    }
  }

  return true;
});

export default router;
