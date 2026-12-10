import { Request, Response } from 'express';
import {
  GENERIC_RESEND_MESSAGE,
  mobileCustomerVerificationService,
  MobileVerificationError,
} from '../services/mobileCustomerVerification.service';

export class MobileCustomerVerificationController {
  public static async resend(req: Request, res: Response) {
    try {
      const result = await mobileCustomerVerificationService.resend(req.body.email);
      if (result.rateLimited) {
        return res.status(429).json({
          success: false,
          code: 'RESEND_RATE_LIMITED',
          message: GENERIC_RESEND_MESSAGE,
        });
      }
      return res.status(202).json({
        success: true,
        message: GENERIC_RESEND_MESSAGE,
      });
    } catch (error) {
      if (error instanceof MobileVerificationError) {
        return res.status(error.statusCode).json({
          success: false,
          code: error.code,
          error: error.message,
        });
      }
      console.error('[MobileCustomerVerification] Unexpected resend failure.');
      return res.status(500).json({
        success: false,
        code: 'VERIFICATION_UNAVAILABLE',
        error: 'Customer verification is temporarily unavailable.',
      });
    }
  }

  public static async activate(req: Request, res: Response) {
    try {
      await mobileCustomerVerificationService.activate(req.body.token);
      return res.status(200).json({
        success: true,
        data: {
          status: 'verified',
          message: 'Your CarCare account is activated. You can now sign in through the app.',
        },
      });
    } catch (error) {
      if (error instanceof MobileVerificationError) {
        return res.status(error.statusCode).json({
          success: false,
          code: error.code,
          error: error.message,
        });
      }
      console.error('[MobileCustomerVerification] Unexpected activation failure.');
      return res.status(500).json({
        success: false,
        code: 'VERIFICATION_UNAVAILABLE',
        error: 'Customer verification is temporarily unavailable.',
      });
    }
  }
}
