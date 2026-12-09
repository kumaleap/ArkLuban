import abilityTest from './Ability.test';
import largePngBenchmark from './LargePngBenchmark.test';

export default function testsuite(): void {
  abilityTest();
  largePngBenchmark();
}
