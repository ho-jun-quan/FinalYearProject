import { Router } from 'express';
import { z } from 'zod';
import { validateRequest } from '../middlewares/validate.middleware';
import { MobileCustomerVerificationController } from '../controllers/mobileCustomerVerification.controller';

const router = Router();

router.post(
  '/resend',
  validateRequest(z.object({
    body: z.object({
      email: z.string().trim().email().max(255),
    }),
  })),
  MobileCustomerVerificationController.resend
);

router.post(
  '/activate',
  validateRequest(z.object({
    body: z.object({
      token: z.string().regex(/^[A-Za-z0-9_-]{43}$/),
    }),
  })),
  MobileCustomerVerificationController.activate
);

export default router;
