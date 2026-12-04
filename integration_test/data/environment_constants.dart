const homeserver = String.fromEnvironment(
  'HOMESERVER',
  defaultValue: '10.0.2.2',
);
const user1Name = String.fromEnvironment('USER1_NAME', defaultValue: 'alice');
const user1Pw = String.fromEnvironment(
  'USER1_PW',
  defaultValue: 'AliceInWonderland',
);
const user2Name = String.fromEnvironment('USER2_NAME', defaultValue: 'bob');
const user2Pw = String.fromEnvironment(
  'USER2_PW',
  defaultValue: 'JoWirSchaffenDas',
);

const passphrase1 = String.fromEnvironment(
  'PASSPHRASE_1',
  defaultValue: '1234567890aB%',
);

const privateUser1Name = String.fromEnvironment('PRIVATE_USER1_NAME', defaultValue: 'private_alice');
const privateUser1Pw = String.fromEnvironment('PRIVATE_USER1_PW', defaultValue: 'PrivateAliceInWonderland!');
const privateUser2Name = String.fromEnvironment('PRIVATE_USER2_NAME', defaultValue: 'private_bob');
const privateUser2Pw = String.fromEnvironment('PRIVATE_USER2_PW', defaultValue: 'PrivateBobInWonderland!');
