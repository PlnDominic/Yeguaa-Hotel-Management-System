import { HOTEL_NAME, HOTEL_WORDMARK } from '../lib/hotelBrand';

export default function HotelWordmark({ className }) {
  return <img src={HOTEL_WORDMARK} alt={HOTEL_NAME} width={1600} height={143} className={className} />;
}
