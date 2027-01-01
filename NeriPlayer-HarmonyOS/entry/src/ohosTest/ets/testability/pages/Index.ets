import { AnnualReportPage } from '../../../../main/ets/view/pages/AnnualReportPage';
import { Router } from '../../../../main/ets/view/Router';
import { annualFixture } from '../../test/AnnualFixture';

@Entry
@Component
struct Index {
  @State message: string = 'Hello World';
  @StorageProp('test.annual') annual: boolean = false;
  private stack: NavPathStack = new NavPathStack();

  @Builder
  destination(name: string) {
    if (name === Router.ANNUAL) {
      AnnualReportPage({ loadEdition: annualFixture })
    }
  }

  build() {
    if (this.annual) {
      Navigation(this.stack) {
        Button('年度测试').id('annual.fixture').onClick(() => Router.push(Router.ANNUAL))
      }
      .mode(NavigationMode.Stack)
      .navDestination(this.destination)
      .onAppear(() => {
        Router.attach(this.stack, this.getUIContext());
        AppStorage.setOrCreate('abilityContext', this.getUIContext().getHostContext());
      })
      .onDisAppear(() => Router.detach())
    } else {
      Row() {
        Column() {
          Text(this.message)
            .fontSize(50)
            .fontWeight(FontWeight.Bold)
        }
        .width('100%')
      }
      .height('100%')
    }
  }
}
