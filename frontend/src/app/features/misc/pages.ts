import { Component } from '@angular/core';
import { RouterLink } from '@angular/router';

@Component({
  selector: 'app-not-found-page',
  imports: [RouterLink],
  template: `
    <h1 tabindex="-1">Page not found</h1>
    <p>There is no page at this address. Check the address, or go to the <a routerLink="/dashboard">dashboard</a>.</p>
  `,
})
export class NotFoundPage {}

@Component({
  selector: 'app-not-allowed-page',
  imports: [RouterLink],
  template: `
    <h1 tabindex="-1">You cannot do this with your role</h1>
    <p>Creating claims, changing their status and posting payments need the Biller role.</p>
    <p>Sign out and sign in again as a biller, or go back to the <a routerLink="/claims">claims list</a>.</p>
  `,
})
export class NotAllowedPage {}
