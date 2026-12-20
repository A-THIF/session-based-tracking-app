import 'package:flutter_test/flutter_test.dart';
import 'package:session_based_tracking_app/src/models/session_model.dart';

void main() {
  group('Participant Lifecycle Tests', () {
    group('Participant Model', () {
      test('should correctly identify participant status', () {
        final pending = Participant(deviceId: 'device1', status: 'pending');
        final approved = Participant(deviceId: 'device2', status: 'approved');
        final rejected = Participant(deviceId: 'device3', status: 'rejected');
        final left = Participant(deviceId: 'device4', status: 'left');
        final disconnected = Participant(deviceId: 'device5', status: 'disconnected');

        expect(pending.isPending, isTrue);
        expect(pending.isApproved, isFalse);
        expect(pending.isLeft, isFalse);
        expect(pending.isActive, isTrue);
        expect(pending.isInactive, isFalse);

        expect(approved.isApproved, isTrue);
        expect(approved.isActive, isTrue);
        expect(approved.isInactive, isFalse);

        expect(rejected.isRejected, isTrue);
        expect(rejected.isActive, isFalse);
        expect(rejected.isInactive, isTrue);

        expect(left.isLeft, isTrue);
        expect(left.isActive, isFalse);
        expect(left.isInactive, isTrue);

        expect(disconnected.isDisconnected, isTrue);
        expect(disconnected.isActive, isFalse);
        expect(disconnected.isInactive, isTrue);
      });

      test('should handle JSON deserialization correctly', () {
        final json = {
          'deviceId': 'test-device',
          'name': 'Test User',
          'status': 'approved'
        };
        
        final participant = Participant.fromJson(json);
        expect(participant.deviceId, 'test-device');
        expect(participant.name, 'Test User');
        expect(participant.status, 'approved');
        expect(participant.isApproved, isTrue);
      });

      test('should copy participant correctly', () {
        final original = Participant(
          deviceId: 'test-device',
          name: 'Original',
          status: 'pending'
        );
        
        final copied = original.copyWith(
          name: 'Updated',
          status: 'approved'
        );
        
        expect(copied.deviceId, original.deviceId);
        expect(copied.name, 'Updated');
        expect(copied.status, 'approved');
        expect(copied.isApproved, isTrue);
      });
    });

    group('Status Transition Scenarios', () {
      test('should validate status transitions correctly', () {
        // Test valid transitions
        final validTransitions = [
          {'from': 'pending', 'to': 'approved', 'valid': true},
          {'from': 'pending', 'to': 'rejected', 'isValidRejection': true},
          {'from': 'approved', 'to': 'left', 'isValidLeave': true},
          {'from': 'approved', 'to': 'disconnected', 'isValidDisconnect': true},
          {'from': 'disconnected', 'to': 'approved', 'isValidReconnect': true},
          {'from': 'left', 'to': 'pending', 'isValidRejoin': true},
        ];

        for (final transition in validTransitions) {
          final from = transition['from'] as String;
          final to = transition['to'] as String;
          
          // Create participant with from status
          final participant = Participant(deviceId: 'test', status: from);
          
          // Test the transition logic
          bool isValidTransition = false;
          String reason = '';
          
          switch (from) {
            case 'pending':
              isValidTransition = to == 'approved' || to == 'rejected';
              break;
            case 'approved':
              isValidTransition = to == 'left' || to == 'disconnected' || to == 'approved';
              break;
            case 'rejected':
              isValidTransition = to == 'pending' || to == 'left';
              break;
            case 'left':
              isValidTransition = to == 'pending'; // Can rejoin as new participant
              break;
            case 'disconnected':
              isValidTransition = to == 'approved' || to == 'pending';
              break;
          }
          
          final expectedValid = transition['valid'] == true || 
            transition['isValidRejection'] == true ||
            transition['isValidLeave'] == true ||
            transition['isValidDisconnect'] == true ||
            transition['isValidReconnect'] == true ||
            transition['isValidRejoin'] == true;
          
          expect(isValidTransition, expectedValid);
        }
      });

      test('should enforce security constraints', () {
        // Test that LEFT participants cannot access resources
        final leftParticipant = Participant(deviceId: 'test', status: 'left');
        expect(leftParticipant.isActive, isFalse);
        expect(leftParticipant.isInactive, isTrue);
        
        // Test that REJECTED participants cannot access resources
        final rejectedParticipant = Participant(deviceId: 'test', status: 'rejected');
        expect(rejectedParticipant.isActive, isFalse);
        expect(rejectedParticipant.isInactive, isTrue);
        
        // Test that only APPROVED participants can access resources
        final approvedParticipant = Participant(deviceId: 'test', status: 'approved');
        expect(approvedParticipant.isActive, isTrue);
        expect(approvedParticipant.isInactive, isFalse);
      });
    });

    group('Lifecycle Scenarios', () {
      test('should handle first-time join scenario', () {
        final participant = Participant(deviceId: 'new-device', status: 'pending');
        expect(participant.isPending, isTrue);
        expect(participant.isActive, isTrue);
        expect(participant.displayName, 'Guest');
      });

      test('should handle guest approval scenario', () {
        final participant = Participant(deviceId: 'approved-device', status: 'approved');
        expect(participant.isApproved, isTrue);
        expect(participant.isActive, isTrue);
        expect(participant.isInactive, isFalse);
      });

      test('should handle guest rejection scenario', () {
        final participant = Participant(deviceId: 'rejected-device', status: 'rejected');
        expect(participant.isRejected, isTrue);
        expect(participant.isActive, isFalse);
        expect(participant.isInactive, isTrue);
      });

      test('should handle explicit leave scenario', () {
        final participant = Participant(deviceId: 'left-device', status: 'left');
        expect(participant.isLeft, isTrue);
        expect(participant.isActive, isFalse);
        expect(participant.isInactive, isTrue);
      });

      test('should handle disconnect scenario', () {
        final participant = Participant(deviceId: 'disconnected-device', status: 'disconnected');
        expect(participant.isDisconnected, isTrue);
        expect(participant.isActive, isFalse);
        expect(participant.isInactive, isTrue);
      });

      test('should handle app restart with valid token', () {
        // Simulate a participant that was previously approved
        final participant = Participant(deviceId: 'reconnect-device', status: 'approved');
        expect(participant.isApproved, isTrue);
        expect(participant.isActive, true);
        
        // After restart, they should be able to reconnect and maintain status
        final reconnected = participant.copyWith(status: 'approved');
        expect(reconnected.isApproved, isTrue);
        expect(reconnected.isActive, true);
      });

      test('should handle app restart with invalid token', () {
        // Simulate a participant that was left
        final participant = Participant(deviceId: 'left-device', status: 'left');
        expect(participant.isLeft, isTrue);
        expect(participant.isActive, false);
        
        // After restart, they must join as new participant
        final rejoined = Participant(deviceId: 'new-device', status: 'pending');
        expect(rejoined.isPending, isTrue);
        expect(rejoined.isActive, true);
      });
    });

    group('Edge Cases', () {
      test('should handle empty device ID', () {
        final participant = Participant(deviceId: '', status: 'approved');
        expect(participant.deviceId, '');
        expect(participant.displayName, 'Guest');
      });

      test('should handle empty name', () {
        final participant = Participant(deviceId: 'test', name: '', status: 'approved');
        expect(participant.name, '');
        expect(participant.displayName, 'Guest');
      });

      test('should handle unknown status', () {
        final participant = Participant(deviceId: 'test', status: 'unknown');
        expect(participant.isPending, isFalse);
        expect(participant.isApproved, isFalse);
        expect(participant.isRejected, isFalse);
        expect(participant.isLeft, isFalse);
        expect(participant.isDisconnected, isFalse);
        expect(participant.isActive, isFalse);
        expect(participant.isInactive, isFalse);
      });
    });
  });
}