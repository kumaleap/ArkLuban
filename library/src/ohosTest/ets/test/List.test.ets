import abilityTest from './Ability.test';
import largePngBenchmark from './LargePngBenchmark.test';
import mixedImageBenchmark from './MixedImageBenchmark.test';

export default function testsuite(): void {
  abilityTest();
  largePngBenchmark();
  mixedImageBenchmark();
}
