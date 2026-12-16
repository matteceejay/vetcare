// Vaccination drive: thousands of pet owners rush to book at the same time.
//   k6 run -e BASE_URL=http://<alb-hostname> load-test/vaccination-spike.js
// Change the peak with -e PEAK=800
import http from 'k6/http';
import { check, sleep } from 'k6';

const BASE = __ENV.BASE_URL || 'http://localhost:8080';
const PEAK = Number(__ENV.PEAK || 400);

export const options = {
  scenarios: {
    vaccination_drive: {
      executor: 'ramping-vus',
      startVUs: 5,
      stages: [
        { duration: '2m', target: 20 },          // normal morning
        { duration: '1m', target: PEAK },        // drive announced: sudden spike
        { duration: '6m', target: PEAK },        // stay at peak (watch HPA + Karpenter)
        { duration: '2m', target: 20 },          // calms down
        { duration: '3m', target: 20 },          // watch scale-in
      ],
    },
  },
  thresholds: {
    http_req_failed: ['rate<0.01'],              // under 1% errors
    'http_req_duration{name:book}': ['p(95)<500'],
  },
};

const pets = ['Rex', 'Luna', 'Max', 'Bella', 'Milo', 'Coco', 'Simba', 'Daisy'];

export default function () {
  http.get(`${BASE}/api/services`, { tags: { name: 'services' } });

  const id = `${__VU}-${__ITER}`;
  const res = http.post(`${BASE}/api/appointments`, JSON.stringify({
    owner_name: `Owner ${id}`,
    owner_email: `owner${__VU}@example.com`,
    pet_name: pets[__ITER % pets.length],
    species: __ITER % 3 === 0 ? 'cat' : 'dog',
    service_id: 'vaccination',
    start_time: new Date(Date.now() + 86400000 * (1 + (__ITER % 14))).toISOString(),
  }), { headers: { 'Content-Type': 'application/json' }, tags: { name: 'book' } });

  check(res, { 'booked': (r) => r.status === 201 });
  sleep(1);
}
