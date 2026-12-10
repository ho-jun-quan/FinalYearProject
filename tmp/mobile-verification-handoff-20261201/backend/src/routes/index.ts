import { Router } from 'express';
import authRoutes from './auth.routes';
import appointmentRoutes from './appointment.routes';
import emergencyRoutes from './emergency.routes';
import telemetryRoutes from './telemetry.routes';
import checklistRoutes from './checklist.routes';
import staffRoutes from './staff.routes';
import workshopRoutes from './workshop.routes';
import mobileCustomerVerificationRoutes from './mobileCustomerVerification.routes';

const router = Router();

router.get('/health', (req, res) => {
  res.status(200).json({
    status: 'healthy',
    timestamp: new Date().toISOString(),
    service: 'CarCare Online Workshop Portal API',
  });
});

router.use('/auth', authRoutes);
router.use('/appointments', appointmentRoutes);
router.use('/emergency', emergencyRoutes);
router.use('/telemetry', telemetryRoutes);
router.use('/checklists', checklistRoutes);
router.use('/staff', staffRoutes);
router.use('/workshop', workshopRoutes);
router.use('/mobile/customer-verification', mobileCustomerVerificationRoutes);

export default router;
