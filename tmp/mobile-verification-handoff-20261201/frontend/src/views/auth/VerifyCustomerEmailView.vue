<script setup lang="ts">
import { onMounted, ref } from 'vue';
import { useRoute } from 'vue-router';
import { AlertCircle, CheckCircle2, Loader2, MailCheck, Send } from 'lucide-vue-next';
import { publicApi } from '../../services/api';

const route = useRoute();
const status = ref<'ready' | 'loading' | 'success' | 'error'>('ready');
const message = ref('');
const activationToken = ref('');
const resendEmail = ref('');
const resendMessage = ref('');
const resendState = ref<'idle' | 'loading' | 'success' | 'error'>('idle');

onMounted(() => {
  activationToken.value = new URLSearchParams(route.hash.replace(/^#/, '')).get('token') || '';
  if (!activationToken.value) {
    status.value = 'error';
    message.value = 'This activation link is invalid or incomplete.';
    return;
  }

  window.history.replaceState(
    window.history.state,
    '',
    `${window.location.pathname}${window.location.search}`
  );
});

const activate = async () => {
  if (!activationToken.value) return;
  status.value = 'loading';
  try {
    const response = await publicApi.post('/mobile/customer-verification/activate', {
      token: activationToken.value,
    });
    status.value = 'success';
    message.value = response.data.data.message;
  } catch (error: any) {
    status.value = 'error';
    message.value = error.response?.data?.error || 'We could not activate this account. The link may be invalid or expired.';
  }
};

const resend = async () => {
  resendState.value = 'loading';
  resendMessage.value = '';
  try {
    const response = await publicApi.post('/mobile/customer-verification/resend', {
      email: resendEmail.value,
    });
    resendState.value = 'success';
    resendMessage.value = response.data.message;
  } catch (error: any) {
    resendState.value = 'error';
    resendMessage.value =
      error.response?.data?.message ||
      error.response?.data?.error ||
      'We could not send an activation email. Please try again later.';
  }
};
</script>

<template>
  <div class="text-center py-6">
    <div v-if="status === 'loading'" class="py-4">
      <Loader2 class="h-10 w-10 text-blue-500 animate-spin mx-auto mb-4" />
      <h3 class="text-lg font-bold text-white mb-2">Activating your account</h3>
      <p class="text-xs text-slate-400">Please keep this page open while we verify your link.</p>
    </div>

    <div v-else-if="status === 'ready'" class="py-4">
      <div class="h-14 w-14 rounded-full bg-blue-500/10 text-blue-400 mx-auto flex items-center justify-center mb-4">
        <MailCheck class="h-8 w-8" />
      </div>
      <h3 class="text-xl font-bold text-white mb-2">Confirm your email</h3>
      <p class="text-sm text-slate-300 mb-6">Continue to activate your CarCare customer account.</p>
      <button
        type="button"
        @click="activate"
        class="px-5 py-2.5 bg-blue-600 hover:bg-blue-500 text-white rounded-lg text-sm font-semibold transition"
      >
        Activate account
      </button>
    </div>

    <div v-else-if="status === 'success'" class="py-4">
      <div class="h-14 w-14 rounded-full bg-emerald-500/10 text-emerald-400 mx-auto flex items-center justify-center mb-4">
        <CheckCircle2 class="h-8 w-8" />
      </div>
      <h3 class="text-xl font-bold text-white mb-2">Account activated</h3>
      <p class="text-sm text-slate-300">{{ message }}</p>
      <p class="text-xs text-slate-400 mt-4">Return to the CarCare mobile app and sign in.</p>
    </div>

    <div v-else class="py-4">
      <div class="h-14 w-14 rounded-full bg-rose-500/10 text-rose-400 mx-auto flex items-center justify-center mb-4">
        <AlertCircle class="h-8 w-8" />
      </div>
      <h3 class="text-xl font-bold text-white mb-2">Activation unsuccessful</h3>
      <p class="text-sm text-rose-300 mb-6">{{ message }}</p>

      <div class="bg-slate-950 border border-slate-800 rounded-xl p-4 text-left">
        <p class="text-xs font-bold text-slate-300 uppercase tracking-wider mb-2 flex items-center gap-2">
          <MailCheck class="h-4 w-4 text-blue-400" />
          Request another activation email
        </p>
        <p class="text-xs text-slate-400 mb-3">
          Enter your registration email. If the account is eligible, we will send a new link.
        </p>
        <p
          v-if="resendMessage"
          class="text-xs p-2.5 rounded mb-3"
          :class="resendState === 'success' ? 'bg-emerald-500/10 text-emerald-300' : 'bg-rose-500/10 text-rose-300'"
        >
          {{ resendMessage }}
        </p>
        <form @submit.prevent="resend" class="flex gap-2">
          <input
            v-model="resendEmail"
            type="email"
            required
            maxlength="255"
            autocomplete="email"
            placeholder="you@example.com"
            class="min-w-0 flex-1 px-3 py-2 bg-slate-900 border border-slate-700 rounded-lg text-white text-xs placeholder-slate-500 focus:outline-none focus:border-blue-500"
          />
          <button
            type="submit"
            :disabled="resendState === 'loading'"
            class="px-3 py-2 bg-blue-600 hover:bg-blue-500 disabled:opacity-50 text-white text-xs font-semibold rounded-lg flex items-center gap-1"
          >
            <Send class="h-3.5 w-3.5" />
            <span>{{ resendState === 'loading' ? 'Sending...' : 'Resend' }}</span>
          </button>
        </form>
      </div>
    </div>
  </div>
</template>
